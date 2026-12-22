//
//  LocalAssetsController.swift
//  Arya
//
//  Read-only endpoints behind the "Show Local" panel:
//
//  GET /api/local/assets?tmdbId=&title=&year=&mediaType=&collectionKind=
//      Lists the artwork currently on disk for a title. Built fresh from the
//      filesystem on every call and marked no-store, so it always reflects
//      the current state of ASSET_PATH.
//
//  GET /api/local/thumb?path=<relative>&w=<px>
//      A downscaled preview of one on-disk file (libvips). Clients append the
//      file's mtime to the URL, so a replaced file gets a new URL.
//
//  GET /api/local/file?path=<relative>
//      The original file, for the full-size viewer.
//
//  POST /api/local/delete  { "paths": ["<relative>", ...] }
//      Deletes the listed image files. Each path goes through the same
//      confinement as above, so only image files under ASSET_PATH can be
//      removed; folders are never deleted. Partial success is reported per
//      file rather than failing the whole request.
//
//  POST /api/local/slots  { mediaType, tmdbId, title, year, collectionKind,
//                           slots: [{ kind, season, episode, movieMediuxId }] }
//      For the galleries' "On disk" badges and "Save missing": the files
//      already filling each artwork slot of the title, read from disk on
//      every call. Film artwork from a Collection Set is looked up in that
//      film's own folder (resolved through Mediux, as saving does).
//
//  Paths are relative to ASSET_PATH and are confined to it (no "..", no
//  absolute paths, no symlink escape, image extensions only).
//

import Vapor

struct LocalAssetsController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        let local = routes.grouped("local")
        local.get("assets", use: assets)
        local.get("thumb", use: thumb)
        local.get("file", use: file)
        local.post("delete", use: delete)
        local.post("slots", use: slots)
    }

    // MARK: - Listing

    @Sendable
    func assets(req: Request) async throws -> Response {
        let state = try req.appStateOrAbort()
        let q = try req.query.decode(LocalAssetsQuery.self)

        guard let mediaType = MediaType(rawValue: q.mediaType) else {
            throw Abort(.badRequest, reason: "Invalid mediaType.")
        }

        let service = LocalAssetService(assetRoot: state.config.assetPath)
        let listing: LocalAssetListing
        switch mediaType {
        case .tv, .movie:
            let item = ResolvedItem(tmdbId: q.tmdbId, title: q.title, year: q.year ?? "")
            listing = service.listing(item: item, kinds: [mediaType])
        case .collection:
            // Collections: folder is the plain collection name, no year/ID.
            let item = ResolvedItem(tmdbId: q.tmdbId, title: q.title, year: "", isCollection: true)
            listing = service.collectionListing(item: item, collectionKind: q.collectionKind)
        }

        let response = try await LocalAssetsResponse(listing).encodeResponse(for: req)
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return response
    }

    // MARK: - Thumbnail

    @Sendable
    func thumb(req: Request) async throws -> Response {
        let state = try req.appStateOrAbort()
        let absolute = try resolve(req: req, state: state)

        let requested = req.query[Int.self, at: "w"] ?? 320
        let width = min(max(requested, 64), 1000)

        let attrs = try? FileManager.default.attributesOfItem(atPath: absolute)
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        let mtime = Int((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
        let cacheKey = "\(absolute)|\(size)|\(mtime)|\(width)"

        let thumbnail: LocalThumbnail
        if let cached = await state.localThumbCache.get(cacheKey) {
            thumbnail = cached
        } else {
            do {
                let result = try await state.imageProcessor.thumbnail(ofFileAt: absolute, width: width)
                thumbnail = LocalThumbnail(data: result.data, contentType: result.contentType)
                await state.localThumbCache.set(cacheKey, value: thumbnail)
            } catch {
                req.logger.warning("Local thumbnail failed for \(absolute): \(error)")
                throw Abort(.unprocessableEntity, reason: "Could not render a preview of that file.")
            }
        }

        var headers = HTTPHeaders()
        headers.add(name: .contentType, value: thumbnail.contentType)
        // The URL carries the file's mtime, so it is safe to cache privately.
        headers.add(name: .cacheControl, value: "private, max-age=86400")
        return Response(status: .ok, headers: headers, body: .init(data: thumbnail.data))
    }

    // MARK: - Original file

    @Sendable
    func file(req: Request) async throws -> Response {
        let state = try req.appStateOrAbort()
        let absolute = try resolve(req: req, state: state)
        let response = req.fileio.streamFile(at: absolute)
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-cache")
        return response
    }

    // MARK: - Slots already on disk

    @Sendable
    func slots(req: Request) async throws -> LocalSlotsResponse {
        let state = try req.appStateOrAbort()
        let body = try req.content.decode(LocalSlotsRequest.self)

        guard let mediaType = MediaType(rawValue: body.mediaType) else {
            throw Abort(.badRequest, reason: "Invalid mediaType.")
        }
        guard body.slots.count <= 2000 else {
            throw Abort(.badRequest, reason: "Too many slots in one request (max 2000).")
        }

        let service = LocalAssetService(assetRoot: state.config.assetPath)
        let isCollection = (mediaType == .collection)
        let item = ResolvedItem(
            tmdbId: body.tmdbId, title: body.title,
            year: isCollection ? "" : (body.year ?? ""), isCollection: isCollection
        )

        // One folder scan for the title, plus one per film of a Collection Set.
        let ownFolder = service.existingFolder(item: item, mediaType: mediaType, collectionKind: body.collectionKind)
        let ownIndex = ownFolder.map { service.slotIndex(folder: $0) } ?? [:]

        var filmIndexes: [Int: [String: [LocalAssetFile]]] = [:]
        if isCollection {
            let filmIds = Set(body.slots.compactMap { $0.movieMediuxId }.filter { $0 > 0 })
            for id in filmIds.sorted() {
                do {
                    let movie = try await state.mediux.movieForSave(mediuxId: id)
                    let film = ResolvedItem(
                        tmdbId: movie.tmdbId, title: movie.title, year: movie.year.map(String.init) ?? ""
                    )
                    let folder = service.existingFolder(item: film, mediaType: .movie, collectionKind: nil)
                    filmIndexes[id] = folder.map { service.slotIndex(folder: $0) } ?? [:]
                } catch {
                    req.logger.warning("Local slots: could not resolve Mediux film \(id): \(error)")
                }
            }
        }

        let results = body.slots.map { (slot: LocalSlotQueryDTO) -> LocalSlotResultDTO in
            let folderIndex: [String: [LocalAssetFile]]?
            if let film = slot.movieMediuxId, film > 0 {
                folderIndex = isCollection ? filmIndexes[film] : nil
            } else {
                folderIndex = ownIndex
            }
            let query = LocalAssetService.SlotQuery(kind: slot.kind, season: slot.season, episode: slot.episode)
            guard let index = folderIndex, let key = query.indexKey else {
                return LocalSlotResultDTO(
                    kind: slot.kind, season: slot.season, episode: slot.episode,
                    movieMediuxId: slot.movieMediuxId, known: false, files: []
                )
            }
            return LocalSlotResultDTO(
                kind: slot.kind, season: slot.season, episode: slot.episode,
                movieMediuxId: slot.movieMediuxId, known: true,
                files: (index[key] ?? []).map(LocalAssetFileDTO.init)
            )
        }
        return LocalSlotsResponse(slots: results)
    }

    // MARK: - Delete

    @Sendable
    func delete(req: Request) async throws -> LocalDeleteResponse {
        let state = try req.appStateOrAbort()
        let body = try req.content.decode(LocalDeleteRequest.self)

        guard !body.paths.isEmpty else {
            throw Abort(.badRequest, reason: "No files selected.")
        }
        guard body.paths.count <= 1000 else {
            throw Abort(.badRequest, reason: "Too many files in one request (max 1000).")
        }

        let service = LocalAssetService(assetRoot: state.config.assetPath)
        var deleted: [String] = []
        var failed: [LocalDeleteFailure] = []

        for relative in Set(body.paths).sorted() {
            guard let absolute = service.absolutePath(forRelative: relative) else {
                failed.append(LocalDeleteFailure(path: relative, error: "Not found or not allowed."))
                continue
            }
            do {
                try FileManager.default.removeItem(atPath: absolute)
                deleted.append(relative)
                req.logger.info("Show Local: deleted \(absolute)")
            } catch {
                failed.append(LocalDeleteFailure(path: relative, error: error.localizedDescription))
            }
        }
        return LocalDeleteResponse(deleted: deleted, failed: failed)
    }

    // MARK: - Helpers

    private func resolve(req: Request, state: AppState) throws -> String {
        guard let relative = req.query[String.self, at: "path"], !relative.isEmpty else {
            throw Abort(.badRequest, reason: "Missing 'path'.")
        }
        let service = LocalAssetService(assetRoot: state.config.assetPath)
        guard let absolute = service.absolutePath(forRelative: relative) else {
            throw Abort(.notFound, reason: "File not found.")
        }
        return absolute
    }
}
