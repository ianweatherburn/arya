//
//  TPDbController.swift
//  Arya
//
//  ThePosterDB endpoints (see TPDbService.swift and TPDbModels.swift):
//    GET    /api/tpdb/status                      on/off flags (+ ?check=1: reachable)
//    GET    /api/tpdb/title/:type/:tmdbId         ThePosterDB title for a TMDB item
//                                                 (?title=&year=), or search candidates
//    POST   /api/tpdb/link                        tie a TMDB item to a ThePosterDB title
//    DELETE /api/tpdb/link/:type/:tmdbId          forget that link
//    GET    /api/tpdb/media/:mediaId?page=N       one page of a title's posters
//    GET    /api/tpdb/set/:setId                  a set, its additional posters and sets
//    GET    /api/tpdb/resolve?url=                what a pasted ThePosterDB address is
//    GET    /api/tpdb/thumb?url=                  thumbnail proxy (images.theposterdb.com only)
//    GET    /api/tpdb/poster/:posterId            one full-size poster, to look at before saving
//    POST   /api/tpdb/download                    save one poster under ASSET_PATH
//    POST   /api/tpdb/zip?name=                   upload a ThePosterDB set ZIP (raw body)
//    GET    /api/tpdb/zip/:zipId/:index           preview of one file in an upload
//    POST   /api/tpdb/zip/save                    save one file from an upload
//    DELETE /api/tpdb/zip/:zipId                  discard an upload
//
//  Website routes need "Enable ThePosterDB" and "Read ThePosterDB's website";
//  ZIP routes need "Enable ThePosterDB" and "Import ThePosterDB ZIP files".
//
//  File layout (same title folders as TMDB and Mediux saves):
//    <ASSET_PATH>/<shows|movies>/<Title (Year) {tmdb-ID}>/poster.jpg
//    <ASSET_PATH>/shows/<Title (Year) {tmdb-ID}>/Season01.jpg   (Season00 = Specials)
//    collection folder ("<Name> Collection")/poster.jpg
//  A film's poster from a collection set goes to that film's own folder,
//  found through the poster's ThePosterDB page (which carries its TMDB id).
//  Existing files follow SaveConflictMode, as for TMDB and Mediux.
//

import Vapor

// MARK: - DTOs

struct TPDbStatusDTO: Content {
    let enabled: Bool
    let scrape: Bool
    let zip: Bool
    let reachable: Bool?
    let error: String?
}

struct TPDbLinkRequest: Content {
    let mediaType: String
    let tmdbId: Int
    /// A ThePosterDB title id, or…
    let mediaId: Int?
    /// …a ThePosterDB title or poster address.
    let url: String?
}

struct TPDbDownloadRequest: Content {
    let posterId: Int
    let kind: String              // TPDbAssetKind raw value
    let season: Int?
    let mediaType: String         // "tv" | "movie" | "collection"
    let title: String
    let year: String
    let tmdbId: Int
    /// Set when saving a film's poster from a collection set: the file then
    /// goes to that film's folder.
    let film: Bool?
    /// Mirror horizontally (default false).
    let flip: Bool?
    let onConflict: String?
}

struct TPDbZipSaveRequest: Content {
    let zipId: String
    let index: Int
    let kind: String
    let season: Int?
    let mediaType: String
    let title: String
    let year: String
    let tmdbId: Int
    /// Mirror horizontally (default false).
    let flip: Bool?
    let onConflict: String?
}

extension TPDbTitleMatch: Content {}
extension TPDbMediaRef: Content {}
extension TPDbMediaPage: Content {}
extension TPDbSetDetail: Content {}
extension TPDbURLTarget: Content {}
extension TPDbZipImport: Content {}

// MARK: - Controller

struct TPDbController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        let tpdb = routes.grouped("tpdb")
        tpdb.get("status", use: status)
        tpdb.get("title", ":type", ":tmdbId", use: title)
        tpdb.post("link", use: link)
        tpdb.delete("link", ":type", ":tmdbId", use: unlink)
        tpdb.get("media", ":mediaId", use: media)
        tpdb.get("set", ":setId", use: set)
        tpdb.get("resolve", use: resolve)
        tpdb.get("thumb", use: thumb)
        tpdb.get("poster", ":posterId", use: poster)
        tpdb.post("download", use: download)
        // Streamed to disk: set ZIPs can be hundreds of MB.
        tpdb.on(.POST, "zip", body: .stream, use: zipUpload)
        tpdb.get("zip", ":zipId", ":index", use: zipPreview)
        tpdb.post("zip", "save", use: zipSave)
        tpdb.delete("zip", ":zipId", use: zipDiscard)
    }

    // MARK: Status

    @Sendable
    func status(req: Request) async throws -> TPDbStatusDTO {
        let state = try req.appStateOrAbort()
        let tpdb = state.tpdb
        let enabled = tpdb.isEnabled
        let scrape = tpdb.scrapingAllowed
        let zip = tpdb.zipAllowed
        guard req.query[String.self, at: "check"] != nil, scrape else {
            return TPDbStatusDTO(enabled: enabled, scrape: scrape, zip: zip, reachable: nil, error: nil)
        }
        do {
            try await tpdb.checkReachable()
            return TPDbStatusDTO(enabled: enabled, scrape: scrape, zip: zip, reachable: true, error: nil)
        } catch {
            return TPDbStatusDTO(enabled: enabled, scrape: scrape, zip: zip, reachable: false, error: "\(error)")
        }
    }

    // MARK: Finding a title

    @Sendable
    func title(req: Request) async throws -> TPDbTitleMatch {
        let state = try req.appStateOrAbort()
        let mediaType = try Self.mediaType(req.parameters.get("type"))
        guard let tmdbId = req.parameters.get("tmdbId", as: Int.self), tmdbId > 0 else {
            throw Abort(.badRequest, reason: "Invalid TMDB id.")
        }
        let name = (req.query[String.self, at: "title"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Abort(.badRequest, reason: "Missing title.") }
        let year = req.query[String.self, at: "year"] ?? ""
        return try await Self.run { try await state.tpdb.match(mediaType, tmdbId: tmdbId, title: name, year: year) }
    }

    @Sendable
    func link(req: Request) async throws -> TPDbMediaRef {
        let state = try req.appStateOrAbort()
        let body = try req.content.decode(TPDbLinkRequest.self)
        let mediaType = try Self.mediaType(body.mediaType)
        guard body.tmdbId > 0 else { throw Abort(.badRequest, reason: "Invalid TMDB id.") }

        var mediaId = body.mediaId
        if mediaId == nil, let url = body.url {
            guard let target = TPDbParser.urlTarget(url) else {
                throw Abort(.badRequest, reason: "Not a ThePosterDB title address (theposterdb.com/posters/…).")
            }
            mediaId = target.mediaId
        }
        guard let mediaId, mediaId > 0 else {
            throw Abort(.badRequest, reason: "Give a ThePosterDB title id or a theposterdb.com/posters/… address.")
        }
        return try await Self.run { try await state.tpdb.link(mediaType, tmdbId: body.tmdbId, mediaId: mediaId) }
    }

    @Sendable
    func unlink(req: Request) async throws -> HTTPStatus {
        let state = try req.appStateOrAbort()
        let mediaType = try Self.mediaType(req.parameters.get("type"))
        guard let tmdbId = req.parameters.get("tmdbId", as: Int.self), tmdbId > 0 else {
            throw Abort(.badRequest, reason: "Invalid TMDB id.")
        }
        await state.tpdb.unlink(mediaType, tmdbId: tmdbId)
        return .noContent
    }

    // MARK: Pages

    @Sendable
    func media(req: Request) async throws -> TPDbMediaPage {
        let state = try req.appStateOrAbort()
        guard let mediaId = req.parameters.get("mediaId", as: Int.self), mediaId > 0 else {
            throw Abort(.badRequest, reason: "Invalid ThePosterDB title id.")
        }
        let page = min(max(req.query[Int.self, at: "page"] ?? 1, 1), 200)
        return try await Self.run { try await state.tpdb.mediaPage(mediaId, page: page) }
    }

    @Sendable
    func set(req: Request) async throws -> TPDbSetDetail {
        let state = try req.appStateOrAbort()
        guard let setId = req.parameters.get("setId", as: Int.self), setId > 0 else {
            throw Abort(.badRequest, reason: "Invalid set id.")
        }
        return try await Self.run { try await state.tpdb.set(setId) }
    }

    @Sendable
    func resolve(req: Request) async throws -> TPDbURLTarget {
        let state = try req.appStateOrAbort()
        guard let url = req.query[String.self, at: "url"], !url.isEmpty else {
            throw Abort(.badRequest, reason: "Missing url.")
        }
        return try await Self.run { try await state.tpdb.resolve(url: url) }
    }

    @Sendable
    func thumb(req: Request) async throws -> Response {
        let state = try req.appStateOrAbort()
        guard let url = req.query[String.self, at: "url"], !url.isEmpty else {
            throw Abort(.badRequest, reason: "Missing url.")
        }
        let data = try await Self.run { try await state.tpdb.thumbnail(url: url) }
        return Self.imageResponse(data, maxAge: 86_400)
    }

    /// The original, as saving it would fetch. Kept by the browser for a day,
    /// so looking again does not ask ThePosterDB again.
    @Sendable
    func poster(req: Request) async throws -> Response {
        let state = try req.appStateOrAbort()
        guard let posterId = req.parameters.get("posterId", as: Int.self), posterId > 0 else {
            throw Abort(.badRequest, reason: "Invalid poster id.")
        }
        let data = try await Self.run { try await state.tpdb.original(posterId: posterId) }
        return Self.imageResponse(data, maxAge: 86_400)
    }

    // MARK: Saving from the website

    @Sendable
    func download(req: Request) async throws -> Response {
        let state = try req.appStateOrAbort()
        let body = try req.content.decode(TPDbDownloadRequest.self)
        guard body.posterId > 0 else { throw Abort(.badRequest, reason: "Invalid posterId.") }
        guard state.tpdb.scrapingAllowed else {
            throw Self.abort(state.tpdb.isEnabled ? .scrapingDisabled : .disabled)
        }
        guard let kind = TPDbAssetKind(rawValue: body.kind) else {
            throw Abort(.badRequest, reason: "Invalid kind '\(body.kind)'.")
        }
        var target = SaveTarget(
            mediaType: try Self.mediaType(body.mediaType), tmdbId: body.tmdbId,
            title: body.title, year: body.year, kind: kind, season: body.season
        )

        // A film's poster from a collection set goes to the film's folder.
        if body.film == true {
            guard target.mediaType == .collection, kind == .poster else {
                throw Abort(.badRequest, reason: "film is only for a film's poster in a collection set.")
            }
            let info = try await Self.run { try await state.tpdb.posterInfo(body.posterId) }
            guard let filmId = info.tmdbId, info.mediaType == nil || info.mediaType == "movie" else {
                throw Abort(.unprocessableEntity,
                            reason: "ThePosterDB has no TMDB id for this film, so its folder is unknown. Save it from the film's own search result.")
            }
            // TMDB's own title and year, so the folder matches TMDB saves;
            // ThePosterDB's spelling if TMDB can't be reached.
            let parsed = TPDbParser.splitYear(info.title ?? "")
            var name = parsed.name
            var yearText = parsed.year.map(String.init) ?? ""
            let conn = await state.connection()
            if let tmdb = try? await state.tmdb.details(id: filmId, mediaType: .movie, apiKey: conn.tmdbAPIKey) {
                name = tmdb.displayTitle
                yearText = tmdb.displayYear
            }
            target = SaveTarget(mediaType: .movie, tmdbId: filmId, title: name,
                                year: yearText, kind: .poster, season: nil)
        }

        return try await Self.save(req: req, state: state, target: target, flip: body.flip ?? false,
                                   onConflict: body.onConflict, source: "poster \(body.posterId)") {
            try await Self.run { try await state.tpdb.original(posterId: body.posterId) }
        }
    }

    // MARK: ZIP import

    @Sendable
    func zipUpload(req: Request) async throws -> TPDbZipImport {
        let state = try req.appStateOrAbort()
        guard state.tpdb.zipAllowed else {
            throw Self.abort(state.tpdb.isEnabled ? .zipDisabled : .disabled)
        }
        let name = (req.query[String.self, at: "name"] ?? "upload.zip").trimmingCharacters(in: .whitespacesAndNewlines)
        if let length = req.headers.first(name: .contentLength).flatMap(Int.init), length > TPDbZipStore.maxUploadBytes {
            throw Abort(.payloadTooLarge, reason: "ZIP uploads are limited to \(TPDbZipStore.maxUploadBytes / 1024 / 1024) MB.")
        }

        let path = await state.tpdbZips.newUploadPath()
        guard FileManager.default.createFile(atPath: path.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: path) else {
            throw Abort(.internalServerError, reason: "Could not store the upload.")
        }
        var written = 0
        do {
            for try await var buffer in req.body {
                written += buffer.readableBytes
                guard written <= TPDbZipStore.maxUploadBytes else {
                    throw Abort(.payloadTooLarge, reason: "ZIP uploads are limited to \(TPDbZipStore.maxUploadBytes / 1024 / 1024) MB.")
                }
                if let bytes = buffer.readBytes(length: buffer.readableBytes) {
                    try handle.write(contentsOf: bytes)
                }
            }
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: path)
            throw error
        }
        guard written > 0 else {
            try? FileManager.default.removeItem(at: path)
            throw Abort(.badRequest, reason: "The upload was empty.")
        }

        do {
            let result = try await state.tpdbZips.importZip(at: path, originalName: name)
            req.logger.info("ThePosterDB: imported ZIP '\(name)' with \(result.files.count) images")
            return result
        } catch let error as TPDbZipError {
            throw Abort(.unprocessableEntity, reason: error.description)
        }
    }

    @Sendable
    func zipPreview(req: Request) async throws -> Response {
        let state = try req.appStateOrAbort()
        let (zipId, index) = try Self.zipRef(req)
        let file = try await Self.zipFile(state, zipId, index)
        let width = min(max(req.query[Int.self, at: "w"] ?? 400, 100), 1200)
        let thumb = try await state.imageProcessor.thumbnail(ofFileAt: file.url.path, width: width)
        let response = Response(status: .ok, body: .init(data: thumb.data))
        response.headers.contentType = HTTPMediaType(type: "image", subType: thumb.contentType == "image/png" ? "png" : "jpeg")
        response.headers.replaceOrAdd(name: .cacheControl, value: "private, max-age=3600")
        return response
    }

    @Sendable
    func zipSave(req: Request) async throws -> Response {
        let state = try req.appStateOrAbort()
        let body = try req.content.decode(TPDbZipSaveRequest.self)
        guard state.tpdb.zipAllowed else {
            throw Self.abort(state.tpdb.isEnabled ? .zipDisabled : .disabled)
        }
        guard TPDbZipStore.isSafeId(body.zipId) else { throw Abort(.badRequest, reason: "Invalid zipId.") }
        guard let kind = TPDbAssetKind(rawValue: body.kind) else {
            throw Abort(.badRequest, reason: "Invalid kind '\(body.kind)'.")
        }
        let file = try await Self.zipFile(state, body.zipId, body.index)
        let target = SaveTarget(
            mediaType: try Self.mediaType(body.mediaType), tmdbId: body.tmdbId,
            title: body.title, year: body.year, kind: kind, season: body.season
        )
        return try await Self.save(req: req, state: state, target: target, flip: body.flip ?? false,
                                   onConflict: body.onConflict, source: "ZIP file \(file.entry.fileName)") {
            try Data(contentsOf: file.url)
        }
    }

    @Sendable
    func zipDiscard(req: Request) async throws -> HTTPStatus {
        let state = try req.appStateOrAbort()
        guard let zipId = req.parameters.get("zipId"), TPDbZipStore.isSafeId(zipId) else {
            throw Abort(.badRequest, reason: "Invalid zipId.")
        }
        await state.tpdbZips.discard(zipId)
        return .noContent
    }

    // MARK: - Saving

    struct SaveTarget {
        let mediaType: MediaType
        let tmdbId: Int
        let title: String
        let year: String
        let kind: TPDbAssetKind
        let season: Int?
    }

    /// Writes one image to the title folder, with the same folder, name and
    /// conflict rules as Mediux saves. `fetch` runs only once it is known the
    /// file will be written.
    static func save(
        req: Request, state: AppState, target: SaveTarget, flip: Bool,
        onConflict: String?, source: String,
        fetch: () async throws -> Data
    ) async throws -> Response {
        guard target.tmdbId > 0 else { throw Abort(.badRequest, reason: "Invalid TMDB id.") }
        let baseName: String
        switch target.kind {
        case .poster:
            baseName = "poster"
        case .seasonPoster:
            guard target.mediaType == .tv, let season = target.season, season >= 0 else {
                throw Abort(.badRequest, reason: "A season poster needs a tv item and a season number.")
            }
            baseName = String(format: "Season%02d", season)
        }

        let isCollection = (target.mediaType == .collection)
        let resolved = ResolvedItem(
            tmdbId: target.tmdbId, title: target.title,
            year: isCollection ? "" : target.year, isCollection: isCollection
        )
        let subdirectory = AssetFolderResolver.saveSubdirectory(
            assetRoot: state.config.assetPath, item: resolved,
            mediaType: target.mediaType, collectionKind: nil
        )

        let prefs = await state.configStore.preferences()
        guard let mode = SaveConflictMode.resolve(onConflict, alwaysOverwrite: prefs.overwriteExistingDownloads) else {
            throw Abort(.badRequest, reason: "Invalid onConflict. Use ask, overwrite, or duplicate.")
        }
        let folderURL = URL(fileURLWithPath: state.config.assetPath).appendingPathComponent(subdirectory)
        let existing = FileStore.existingAssetFiles(in: folderURL, baseName: baseName)
        if mode == .ask && !existing.isEmpty {
            return try await DownloadConflictResponse(
                conflict: true, existing: existing, folder: subdirectory
            ).encodeResponse(status: .conflict, for: req)
        }

        let original = try await fetch()
        let processed = try await state.imageProcessor.convert(original, to: "jpg", flip: flip)
        let fileName = "\(baseName).\(processed.fileExtension)"
        var replaced: [String] = []
        let overwrite = (mode == .overwrite)
        if overwrite {
            try FileStore.removeForOverwrite(existing, keeping: fileName, in: folderURL)
            replaced = existing
        }
        let savedURL = try state.fileStore.writeFile(
            data: processed.data, filename: fileName, subdirectory: subdirectory, overwrite: overwrite
        )

        let rootPrefix = state.config.assetPath.hasSuffix("/") ? state.config.assetPath : state.config.assetPath + "/"
        let relative = savedURL.path.hasPrefix(rootPrefix) ? String(savedURL.path.dropFirst(rootPrefix.count)) : savedURL.path
        req.logger.info("ThePosterDB: saved \(target.kind.rawValue) from \(source) to \(savedURL.path)")

        return try await DownloadResponse(
            savedPath: savedURL.path,
            relativePath: relative,
            fileName: savedURL.lastPathComponent,
            folder: subdirectory,
            replaced: replaced.isEmpty ? nil : replaced
        ).encodeResponse(for: req)
    }

    // MARK: - Helpers

    private static func mediaType(_ raw: String?) throws -> MediaType {
        guard let raw, let t = MediaType(rawValue: raw) else {
            throw Abort(.badRequest, reason: "Invalid media type. Use tv, movie or collection.")
        }
        return t
    }

    private static func zipRef(_ req: Request) throws -> (String, Int) {
        guard let zipId = req.parameters.get("zipId"), TPDbZipStore.isSafeId(zipId),
              let index = req.parameters.get("index", as: Int.self), index >= 0 else {
            throw Abort(.badRequest, reason: "Invalid ZIP file reference.")
        }
        return (zipId, index)
    }

    private static func zipFile(_ state: AppState, _ zipId: String, _ index: Int) async throws -> (url: URL, entry: TPDbZipFile) {
        guard state.tpdb.zipAllowed else { throw abort(state.tpdb.isEnabled ? .zipDisabled : .disabled) }
        do {
            return try await state.tpdbZips.file(zipId, index: index)
        } catch let error as TPDbZipError {
            throw Abort(error.isExpired ? .gone : .notFound, reason: error.description)
        }
    }

    private static func imageResponse(_ data: Data, maxAge: Int) -> Response {
        let response = Response(status: .ok, body: .init(data: data))
        let b = [UInt8](data.prefix(4))
        let sub = (b.count >= 4 && b[0] == 0x89 && b[1] == 0x50) ? "png" : (b.first == 0x52 ? "webp" : "jpeg")
        response.headers.contentType = HTTPMediaType(type: "image", subType: sub)
        response.headers.replaceOrAdd(name: .cacheControl, value: "private, max-age=\(maxAge)")
        return response
    }

    /// Runs a ThePosterDB call, turning its errors into plain HTTP errors.
    private static func run<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as TPDbError {
            throw abort(error)
        }
    }

    private static func abort(_ error: TPDbError) -> Abort {
        switch error {
        case .disabled, .scrapingDisabled, .zipDisabled:
            return Abort(.serviceUnavailable, reason: error.description)
        case .notFound:
            return Abort(.notFound, reason: error.description)
        case .rateLimited:
            return Abort(.tooManyRequests, reason: error.description)
        case .blocked, .http, .badResponse:
            return Abort(.badGateway, reason: error.description)
        }
    }
}

private extension TPDbZipError {
    var isExpired: Bool { if case .expired = self { return true }; return false }
}
