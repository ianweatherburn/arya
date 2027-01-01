//
//  MediuxController.swift
//  Arya
//
//  Mediux endpoints (see MediuxService.swift and docs.mediux.io):
//    GET  /api/mediux/status                          is Mediux on and reachable
//    GET  /api/mediux/languages                       Mediux's language list (Settings)
//    GET  /api/mediux/title/:type/:tmdbId             title record + Set headers
//    GET  /api/mediux/set/:type/:setId                one Set with all its artwork
//    GET  /api/mediux/artwork/:type/:tmdbId           title-level artwork by slot
//    GET  /api/mediux/season/:tmdbId/:seasonId/:n     one season's artwork by slot
//    GET  /api/mediux/availability/:type/:tmdbId      counts for Show Local
//    POST /api/mediux/download                        save one image under ASSET_PATH
//
//  :type is tv | movie | collection. Thumbnails are not proxied: the browser
//  loads them from img.mediux.io, which needs no credentials.
//
//  File layout (same title folder as TMDB downloads):
//    <ASSET_PATH>/<shows|movies>/<Title (Year) {tmdb-ID}>/
//        poster.jpg  backdrop.jpg  logo.png  squareArt.jpg
//        Season01.jpg  Season01_background.jpg   season art (title folder root)
//        Season 01/S01E01.jpg ...                title cards (Kometa's season folder)
//  A film's artwork from a Collection Set goes to that film's own folder.
//
//  Existing files follow the same rules as TMDB saves (SaveConflictMode):
//  unless "Always overwrite existing images when saving" is on, a clash
//  replies 409 and the UI asks Overwrite / Keep both / Cancel.
//

import Vapor

// MARK: - DTOs

struct MediuxStatusDTO: Content {
    let enabled: Bool
    let reachable: Bool
    let error: String?
}

struct MediuxLanguageDTO: Content {
    let code: String
    let name: String
}

struct MediuxTitleDTO: Content {
    let tmdbId: Int
    let mediaType: String
    /// false when Mediux has no public record for this TMDB id.
    let onMediux: Bool
    let info: MediuxTitleInfo?
    /// Whether Mediux offers JPG copies, which the image viewer uses.
    var jpgCopies: Bool = false
}

struct MediuxArtworkDTO: Content {
    let artwork: [MediuxArtwork]
}

extension MediuxSetDetail: Content {}
extension MediuxAvailability: Content {}

struct MediuxDownloadRequest: Content {
    let assetId: String
    /// The original's extension, from the artwork's `ext`.
    let ext: String
    let kind: String               // MediuxAssetKind raw value
    let season: Int?
    let episode: Int?
    let mediaType: String          // "tv" | "movie" | "collection"
    let title: String
    let year: String
    let tmdbId: Int
    /// A film's Mediux id when saving its artwork from a Collection Set;
    /// the file then goes to that film's folder.
    let movieMediuxId: Int?
    /// Mirror horizontally (default false).
    let flip: Bool?
    /// "ask" (default) | "overwrite" | "duplicate"; see SaveConflictMode.
    let onConflict: String?
}

// MARK: - Controller

struct MediuxController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        let mediux = routes.grouped("mediux")
        mediux.get("status", use: status)
        mediux.get("languages", use: languages)
        mediux.get("title", ":type", ":tmdbId", use: title)
        mediux.get("set", ":type", ":setId", use: set)
        mediux.get("artwork", ":type", ":tmdbId", use: artwork)
        mediux.get("season", ":tmdbId", ":seasonId", ":seasonNumber", use: season)
        mediux.get("availability", ":type", ":tmdbId", use: availability)
        mediux.post("download", use: download)
    }

    @Sendable
    func status(req: Request) async throws -> MediuxStatusDTO {
        let state = try req.appStateOrAbort()
        guard state.mediux.isEnabled else {
            return MediuxStatusDTO(enabled: false, reachable: false, error: nil)
        }
        do {
            _ = try await state.mediux.languages()
            return MediuxStatusDTO(enabled: true, reachable: true, error: nil)
        } catch {
            return MediuxStatusDTO(enabled: true, reachable: false, error: "\(error)")
        }
    }

    @Sendable
    func languages(req: Request) async throws -> [MediuxLanguageDTO] {
        let state = try req.appStateOrAbort()
        do {
            return try await state.mediux.languages().map { MediuxLanguageDTO(code: $0.code, name: $0.name) }
        } catch let error as MediuxError {
            throw Self.abort(error)
        }
    }

    @Sendable
    func title(req: Request) async throws -> MediuxTitleDTO {
        let state = try req.appStateOrAbort()
        let (mediaType, tmdbId) = try Self.typeAndId(req)
        do {
            let info = try await state.mediux.titleInfo(MediuxFamily(mediaType), tmdbId: tmdbId)
            let jpg = (try? await state.mediux.jpgCopiesOffered()) ?? false
            return MediuxTitleDTO(tmdbId: tmdbId, mediaType: mediaType.rawValue, onMediux: true, info: info, jpgCopies: jpg)
        } catch MediuxError.notOnMediux {
            return MediuxTitleDTO(tmdbId: tmdbId, mediaType: mediaType.rawValue, onMediux: false, info: nil)
        } catch let error as MediuxError {
            throw Self.abort(error)
        }
    }

    @Sendable
    func set(req: Request) async throws -> MediuxSetDetail {
        let state = try req.appStateOrAbort()
        let mediaType = try Self.mediaType(req)
        guard let setId = req.parameters.get("setId", as: Int.self), setId > 0 else {
            throw Abort(.badRequest, reason: "Invalid set id.")
        }
        do {
            return try await state.mediux.setDetail(MediuxFamily(mediaType), setId: setId)
        } catch MediuxError.notOnMediux {
            throw Abort(.notFound, reason: "This set is no longer on Mediux.")
        } catch let error as MediuxError {
            throw Self.abort(error)
        }
    }

    @Sendable
    func artwork(req: Request) async throws -> MediuxArtworkDTO {
        let state = try req.appStateOrAbort()
        let (mediaType, tmdbId) = try Self.typeAndId(req)
        do {
            return MediuxArtworkDTO(artwork: try await state.mediux.titleArtwork(MediuxFamily(mediaType), tmdbId: tmdbId))
        } catch MediuxError.notOnMediux {
            return MediuxArtworkDTO(artwork: [])
        } catch let error as MediuxError {
            throw Self.abort(error)
        }
    }

    @Sendable
    func season(req: Request) async throws -> MediuxArtworkDTO {
        let state = try req.appStateOrAbort()
        guard let tmdbId = req.parameters.get("tmdbId", as: Int.self),
              let seasonId = req.parameters.get("seasonId", as: Int.self), seasonId > 0,
              let seasonNumber = req.parameters.get("seasonNumber", as: Int.self), seasonNumber >= 0 else {
            throw Abort(.badRequest, reason: "Invalid show, season id or season number.")
        }
        do {
            let titles = await state.mediux.episodeTitles(tmdbShowId: tmdbId, seasonNumber: seasonNumber)
            let art = try await state.mediux.seasonArtwork(
                seasonId: seasonId, seasonNumber: seasonNumber, episodeTitles: titles
            )
            return MediuxArtworkDTO(artwork: art)
        } catch MediuxError.notOnMediux {
            return MediuxArtworkDTO(artwork: [])
        } catch let error as MediuxError {
            throw Self.abort(error)
        }
    }

    @Sendable
    func availability(req: Request) async throws -> MediuxAvailability {
        let state = try req.appStateOrAbort()
        let (mediaType, tmdbId) = try Self.typeAndId(req)
        do {
            return try await state.mediux.availability(MediuxFamily(mediaType), tmdbId: tmdbId)
        } catch MediuxError.notOnMediux {
            return MediuxAvailability(posters: 0, backdrops: 0, logos: 0, squareArts: 0, seasons: [])
        } catch let error as MediuxError {
            throw Self.abort(error)
        }
    }

    @Sendable
    func download(req: Request) async throws -> Response {
        let state = try req.appStateOrAbort()
        let body = try req.content.decode(MediuxDownloadRequest.self)

        guard var mediaType = MediaType(rawValue: body.mediaType) else {
            throw Abort(.badRequest, reason: "Invalid mediaType.")
        }
        guard let kind = MediuxAssetKind(rawValue: body.kind) else {
            throw Abort(.badRequest, reason: "Invalid kind '\(body.kind)'.")
        }
        guard MediuxService.isSafeId(body.assetId) else {
            throw Abort(.badRequest, reason: "Invalid assetId.")
        }
        guard MediuxService.allowedExtensions.contains(body.ext.lowercased()) else {
            throw Abort(.badRequest, reason: "Unsupported image type '.\(body.ext)'.")
        }

        // Which title folder: the title itself, or, for a film's artwork in a
        // Collection Set, that film's folder.
        var itemTmdbId = body.tmdbId
        var itemTitle = body.title
        var itemYear = body.year
        if let movieId = body.movieMediuxId {
            guard mediaType == .collection, movieId > 0 else {
                throw Abort(.badRequest, reason: "movieMediuxId is only for a film in a collection set.")
            }
            do {
                let movie = try await state.mediux.movieForSave(mediuxId: movieId)
                itemTmdbId = movie.tmdbId
                itemTitle = movie.title
                itemYear = movie.year.map(String.init) ?? ""
                mediaType = .movie
            } catch let error as MediuxError {
                throw Self.abort(error)
            }
        }

        let target = try Self.target(kind: kind, season: body.season, episode: body.episode, mediaType: mediaType)

        // Same folder rules as TMDB saves (collections: plain name, existing
        // folder reused).
        let isCollection = (mediaType == .collection)
        let resolved = ResolvedItem(
            tmdbId: itemTmdbId, title: itemTitle,
            year: isCollection ? "" : itemYear, isCollection: isCollection
        )
        var subdirectory = AssetFolderResolver.saveSubdirectory(
            assetRoot: state.config.assetPath, item: resolved,
            mediaType: mediaType, collectionKind: nil
        )
        if let folder = target.folder { subdirectory += "/\(folder)" }

        // Collision handling, decided before fetching anything from Mediux.
        let prefs = await state.configStore.preferences()
        guard let mode = SaveConflictMode.resolve(
            body.onConflict, alwaysOverwrite: prefs.overwriteExistingDownloads
        ) else {
            throw Abort(.badRequest, reason: "Invalid onConflict. Use ask, overwrite, or duplicate.")
        }
        let folderURL = URL(fileURLWithPath: state.config.assetPath)
            .appendingPathComponent(subdirectory)
        let existing = FileStore.existingAssetFiles(in: folderURL, baseName: target.baseName)

        if mode == .ask && !existing.isEmpty {
            return try await DownloadConflictResponse(
                conflict: true, existing: existing, folder: subdirectory
            ).encodeResponse(status: .conflict, for: req)
        }

        let processed: ImageProcessor.ProcessedImage
        do {
            let original = try await state.mediux.original(assetId: body.assetId, ext: body.ext)
            processed = try await state.imageProcessor.convert(
                original, to: target.format, flip: body.flip ?? false
            )
        } catch let error as MediuxError {
            throw Self.abort(error)
        }

        let fileName = "\(target.baseName).\(processed.fileExtension)"
        var replaced: [String] = []
        let overwrite = (mode == .overwrite)
        if overwrite {
            try FileStore.removeForOverwrite(existing, keeping: fileName, in: folderURL)
            replaced = existing
        }

        let savedURL = try state.fileStore.writeFile(
            data: processed.data,
            filename: fileName,
            subdirectory: subdirectory,
            overwrite: overwrite
        )

        let rootPrefix = state.config.assetPath.hasSuffix("/")
            ? state.config.assetPath
            : state.config.assetPath + "/"
        let relative = savedURL.path.hasPrefix(rootPrefix)
            ? String(savedURL.path.dropFirst(rootPrefix.count))
            : savedURL.path

        req.logger.info("Mediux: saved \(kind.rawValue) \(body.assetId) to \(savedURL.path)")

        return try await DownloadResponse(
            savedPath: savedURL.path,
            relativePath: relative,
            fileName: savedURL.lastPathComponent,
            folder: subdirectory,
            replaced: replaced.isEmpty ? nil : replaced
        ).encodeResponse(for: req)
    }

    // MARK: - Helpers

    private static func mediaType(_ req: Request) throws -> MediaType {
        guard let raw = req.parameters.get("type"), let mediaType = MediaType(rawValue: raw) else {
            throw Abort(.badRequest, reason: "Invalid media type. Use tv, movie or collection.")
        }
        return mediaType
    }

    private static func typeAndId(_ req: Request) throws -> (MediaType, Int) {
        let mediaType = try mediaType(req)
        guard let id = req.parameters.get("tmdbId", as: Int.self), id > 0 else {
            throw Abort(.badRequest, reason: "Invalid TMDB id.")
        }
        return (mediaType, id)
    }

    /// Folder (relative to the title folder), base file name and required
    /// format for each asset kind. Season art follows Kometa's asset names.
    static func target(
        kind: MediuxAssetKind, season: Int?, episode: Int?, mediaType: MediaType
    ) throws -> (folder: String?, baseName: String, format: String) {
        func two(_ n: Int) -> String { String(format: "%02d", n) }

        switch kind {
        case .poster:    return (nil, "poster", "jpg")
        case .backdrop:  return (nil, "backdrop", "jpg")
        case .logo:      return (nil, "logo", "png")
        case .squareArt: return (nil, "squareArt", "jpg")
        case .seasonPoster:
            guard mediaType == .tv, let season, season >= 0 else {
                throw Abort(.badRequest, reason: "A season poster needs a tv item and a season number.")
            }
            return (nil, "Season\(two(season))", "jpg")
        case .seasonBackdrop:
            guard mediaType == .tv, let season, season >= 0 else {
                throw Abort(.badRequest, reason: "A season backdrop needs a tv item and a season number.")
            }
            return (nil, "Season\(two(season))_background", "jpg")
        case .titlecard:
            guard mediaType == .tv, let season, let episode, season >= 0, episode >= 0 else {
                throw Abort(.badRequest, reason: "A title card needs a tv item, season and episode numbers.")
            }
            return ("Season \(two(season))", "S\(two(season))E\(two(episode))", "jpg")
        }
    }

    /// A short, plain message for the UI. The service's description carries
    /// Mediux's error code and request reference where there is one.
    private static func abort(_ error: MediuxError) -> Abort {
        switch error {
        case .disabled:
            return Abort(.serviceUnavailable, reason: error.description)
        case .notOnMediux:
            return Abort(.notFound, reason: error.description)
        case .rateLimited:
            return Abort(.tooManyRequests, reason: error.description)
        case .unavailable:
            return Abort(.serviceUnavailable, reason: error.description)
        case .api, .badResponse:
            return Abort(.badGateway, reason: error.description)
        }
    }
}
