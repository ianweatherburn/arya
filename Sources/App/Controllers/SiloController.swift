//
//  SiloController.swift
//  Arya
//
//  "Update Silo": pushes the artwork saved on disk to a Silo media server.
//  Same two-step shape as Update Plex (scan, then upload the chosen subset).
//
//  GET  /api/silo/status         { configured, server }
//  POST /api/silo/scan           resolve the Silo item, scan assets, task list
//  POST /api/silo/upload         send the selected tasks to Silo; replies
//                                image by image (see UploadProgress.swift)
//  POST /api/settings/test/silo  check the saved server URL and API key
//  GET  /silo-fetch/:token       PUBLIC. Serves one title card to Silo while
//                                a single apply call is in flight (Silo can
//                                only set episode stills from a URL).
//
//  Silo differences from Plex:
//    - one catalog, so no 4K library and no section mappings;
//    - no square-art slot (skipped with a note);
//    - collections are found by their TMDB source or by name, and take a
//      poster and a backdrop only;
//    - no Overlay label handling (that is a Kometa/Plex concern).
//

import Vapor

// MARK: - DTOs

struct SiloStatusDTO: Content {
    let configured: Bool
    let server: String
}

struct SiloScanRequest: Content {
    let tmdbId: Int
    let title: String
    let year: String
    let mediaType: String          // "tv" | "movie" | "collection"
    /// "movie" (default) or "series": which library folder to look in first
    /// for a collection's artwork.
    let collectionKind: String?
    /// Optional title / year to find a movie or show in Silo by, instead of
    /// its TMDB id. The asset folder is still found from title / year.
    /// searchYear "" means any year.
    let searchTitle: String?
    let searchYear: String?
}

struct SiloTaskDTO: Content {
    let taskId: String
    let type: String               // AssetType.rawValue
    let displayName: String
    let filePath: String
    let contentId: String          // Silo content ID of the target
}

struct SiloScanResponse: Content {
    let tasks: [SiloTaskDTO]
    let assetFolder: String
    let siloTitle: String
    let warnings: [String]
}

struct SiloUploadRequest: Content {
    let tasks: [SiloTaskDTO]
}

// MARK: - Controller

struct SiloController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        let silo = routes.grouped("silo")
        silo.get("status", use: status)
        silo.post("scan", use: scan)
        silo.post("upload", use: upload)
        routes.post("settings", "test", "silo", use: test)
    }

    @Sendable
    func status(req: Request) async throws -> SiloStatusDTO {
        let state = try req.appStateOrAbort()
        let conn = await state.connection()
        return SiloStatusDTO(configured: conn.siloAPIKey != nil, server: conn.siloServer)
    }

    @Sendable
    func test(req: Request) async throws -> ConnectionTestDTO {
        let state = try req.appStateOrAbort()
        let conn = await state.connection()
        guard let key = conn.siloAPIKey else {
            return ConnectionTestDTO(ok: false, error: "Set both the Silo server URL and an API key.")
        }
        do {
            let r = try await state.silo.test(server: conn.siloServer, apiKey: key)
            return ConnectionTestDTO(ok: true, error: "\(r.libraries) \(r.libraries == 1 ? "library" : "libraries")")
        } catch {
            return ConnectionTestDTO(ok: false, error: "\(error)")
        }
    }

    // MARK: - Scan

    @Sendable
    func scan(req: Request) async throws -> SiloScanResponse {
        let state = try req.appStateOrAbort()
        let body = try req.content.decode(SiloScanRequest.self)
        let conn = await state.connection()
        guard let key = conn.siloAPIKey else {
            throw Abort(.unprocessableEntity, reason: SiloService.SiloError.notConfigured.description)
        }
        guard let mediaType = MediaType(rawValue: body.mediaType) else {
            throw Abort(.badRequest, reason: "Invalid mediaType.")
        }
        if mediaType == .collection {
            return try await scanCollection(state: state, conn: conn, apiKey: key, body: body)
        }
        let isMovie = mediaType == .movie
        let item = ResolvedItem(tmdbId: body.tmdbId, title: body.title, year: body.year)
        let libPath = isMovie ? Constants.Media.Types.movies : Constants.Media.Types.shows

        guard let assetFolder = AssetFolderResolver.resolve(
            assetRoot: state.config.assetPath, libraryPath: libPath, item: item
        ) else {
            throw Abort(.unprocessableEntity, reason:
                "Asset folder not found for '\(item.assetFolderName)' under the asset path.")
        }
        let scanner = AssetScanner(metadataPath: assetFolder)
        let assets = scanner.scanAssets()
        guard !assets.isEmpty else {
            throw Abort(.unprocessableEntity, reason: "No uploadable assets found at \(assetFolder).")
        }

        let silo = state.silo
        let server = conn.siloServer
        do {
            let searchTitle = (body.searchTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let siloItem: SiloService.CatalogItem
            if searchTitle.isEmpty {
                guard let found = try await silo.findItem(
                    server: server, apiKey: key, tmdbId: body.tmdbId, isMovie: isMovie,
                    title: body.title, year: body.year
                ) else {
                    throw Abort(.unprocessableEntity, reason:
                        "Not found in Silo: no \(isMovie ? "movie" : "show") has TMDB ID \(body.tmdbId).")
                }
                siloItem = found
            } else {
                let searchYear = (body.searchYear ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                req.logger.info("Silo search override: '\(searchTitle)' year '\(searchYear)' for tmdb-\(body.tmdbId)")
                let rows = try await silo.catalog(server: server, apiKey: key, isMovie: isMovie)
                switch SiloTitleMatch.find(title: searchTitle, year: searchYear, tmdbId: body.tmdbId, in: rows) {
                case .match(let found):
                    siloItem = found
                case .none(let close):
                    let wanted = "'\(searchTitle)'" + (searchYear.isEmpty ? "" : " from \(searchYear)")
                    let hint = close.isEmpty ? "" : " Close: \(close.joined(separator: ", "))."
                    throw Abort(.unprocessableEntity, reason:
                        "Not found in Silo: no \(isMovie ? "movie" : "show") titled \(wanted).\(hint)")
                case .several(let names):
                    throw Abort(.unprocessableEntity, reason:
                        "Not found in Silo: more than one title fits. Enter one of these exactly: "
                        + names.joined(separator: ", ") + ".")
                }
            }

            var tasks: [SiloTaskDTO] = []
            var warnings: [String] = []
            let kindWord = isMovie ? "Movie" : "Show"
            func add(_ type: AssetType, _ name: String, _ path: String, _ contentId: String) {
                tasks.append(SiloTaskDTO(taskId: UUID().uuidString, type: type.rawValue,
                                         displayName: name, filePath: path, contentId: contentId))
            }

            if let p = scanner.findPoster(in: assets) {
                add(isMovie ? .moviePoster : .showPoster, "\(kindWord) Poster", p, siloItem.contentId)
            }
            if let p = scanner.findBackdrop(in: assets) {
                add(isMovie ? .movieBackdrop : .showBackdrop, "\(kindWord) Backdrop", p, siloItem.contentId)
            }
            if let p = scanner.findLogo(in: assets) {
                add(.logo, "\(kindWord) Logo", p, siloItem.contentId)
            }
            if scanner.findSquareArt(in: assets) != nil {
                warnings.append("Square art skipped: Silo has no square-art slot.")
            }

            if !isMovie {
                let seasonPosters = scanner.findSeasonPosters(in: assets)
                let cards = scanner.findEpisodeTitleCards(in: assets)
                if !seasonPosters.isEmpty || !cards.isEmpty {
                    let profileId = try await silo.primaryProfileId(server: server, apiKey: key)
                    let seasons = try await silo.seasons(server: server, apiKey: key, profileId: profileId,
                                                         seriesId: siloItem.contentId)
                    let bySeason = Dictionary(seasons.map { ($0.seasonNumber, $0) }, uniquingKeysWith: { a, _ in a })

                    var missingSeasons: [Int] = []
                    for (n, path) in seasonPosters {
                        if let s = bySeason[n] {
                            add(.seasonPoster, "Season \(String(format: "%02d", n)) Poster", path, s.contentId)
                        } else {
                            missingSeasons.append(n)
                        }
                    }

                    var missingCards = 0
                    let cardSeasons = Set(cards.map { $0.season })
                    var episodesBySeason: [Int: [SiloService.Episode]] = [:]
                    for n in cardSeasons.sorted() where bySeason[n] != nil {
                        episodesBySeason[n] = try await silo.episodes(
                            server: server, apiKey: key, profileId: profileId,
                            seriesId: siloItem.contentId, season: n)
                    }
                    for (s, e, path) in cards {
                        if let ep = episodesBySeason[s]?.first(where: { $0.episodeNumber == e }) {
                            add(.episodeTitleCard, "S\(String(format: "%02d", s))E\(String(format: "%02d", e))",
                                path, ep.contentId)
                        } else {
                            missingCards += 1
                        }
                    }

                    if !missingSeasons.isEmpty {
                        warnings.append("Not in Silo, skipped: season " +
                            missingSeasons.sorted().map(String.init).joined(separator: ", ") + " poster(s).")
                    }
                    if missingCards > 0 {
                        warnings.append("\(missingCards) title card\(missingCards == 1 ? "" : "s") skipped: " +
                            "episode not in Silo.")
                    }
                }
            }

            return SiloScanResponse(tasks: tasks, assetFolder: assetFolder,
                                    siloTitle: siloItem.displayName, warnings: warnings)
        } catch let error as SiloService.SiloError {
            throw Abort(.badGateway, reason: error.description)
        }
    }

    /// A collection: its poster and backdrop, for every Silo collection that
    /// is this one (Silo can hold one per library).
    private func scanCollection(state: AppState, conn: EffectiveConnection, apiKey: String,
                                body: SiloScanRequest) async throws -> SiloScanResponse {
        let item = ResolvedItem(tmdbId: body.tmdbId, title: body.title, year: "", isCollection: true)
        guard let folder = AssetFolderResolver.resolveCollection(
            assetRoot: state.config.assetPath, item: item,
            preferredLibrary: AssetFolderResolver.defaultCollectionLibrary(collectionKind: body.collectionKind)
        ) else {
            throw Abort(.unprocessableEntity, reason:
                "Asset folder not found for '\(item.assetFolderName)' under the asset path.")
        }
        let scanner = AssetScanner(metadataPath: folder)
        let assets = scanner.scanAssets()
        let poster = scanner.findPoster(in: assets), backdrop = scanner.findBackdrop(in: assets)
        guard poster != nil || backdrop != nil else {
            throw Abort(.unprocessableEntity, reason:
                "No collection poster or backdrop found at \(folder). Silo collections take no other artwork.")
        }

        let found: [SiloService.Collection]
        let names: [String: String]
        do {
            found = try await state.silo.findCollections(
                server: conn.siloServer, apiKey: apiKey, tmdbId: body.tmdbId, name: body.title)
            names = found.count < 2 ? [:] : Dictionary(
                try await state.silo.libraries(server: conn.siloServer, apiKey: apiKey).map { ($0.id, $0.name) },
                uniquingKeysWith: { a, _ in a })
        } catch let error as SiloService.SiloError {
            throw Abort(.badGateway, reason: error.description)
        }
        guard !found.isEmpty else {
            throw Abort(.unprocessableEntity, reason:
                "Silo has no collection named '\(body.title)'. Create it in Silo first.")
        }

        var tasks: [SiloTaskDTO] = []
        for c in found {
            let library = c.libraries.compactMap { names[$0] }.joined(separator: ", ")
            let suffix = library.isEmpty ? "" : " (\(library))"
            for (type, label, path) in [(AssetType.collectionPoster, "Collection Poster", poster),
                                        (.collectionBackdrop, "Collection Backdrop", backdrop)] {
                guard let path else { continue }
                tasks.append(SiloTaskDTO(taskId: UUID().uuidString, type: type.rawValue,
                                         displayName: label + suffix, filePath: path, contentId: c.id))
            }
        }
        var skipped: [String] = []
        if scanner.findLogo(in: assets) != nil { skipped.append("logo") }
        if scanner.findSquareArt(in: assets) != nil { skipped.append("square art") }
        return SiloScanResponse(
            tasks: tasks, assetFolder: folder, siloTitle: found[0].title,
            warnings: skipped.isEmpty ? [] : [
                "Skipped \(skipped.joined(separator: " and ")): Silo collections take a poster and a backdrop only."
            ])
    }

    // MARK: - Upload

    @Sendable
    func upload(req: Request) async throws -> Response {
        let state = try req.appStateOrAbort()
        let body = try req.content.decode(SiloUploadRequest.self)
        guard !body.tasks.isEmpty else {
            throw Abort(.badRequest, reason: "No tasks selected for upload.")
        }
        let conn = await state.connection()
        guard let key = conn.siloAPIKey else {
            throw Abort(.unprocessableEntity, reason: SiloService.SiloError.notConfigured.description)
        }
        let assetRoot = URL(fileURLWithPath: state.config.assetPath).standardizedFileURL.path

        // Title cards need a URL Silo can reach this app on.
        let needsCallback = body.tasks.contains { $0.type == AssetType.episodeTitleCard.rawValue }
        let callbackBase = needsCallback ? Self.callbackBase(req: req, configured: state.config.siloCallbackURL) : nil

        let sender = SiloArtworkSender(
            silo: state.silo, tokens: state.siloFetchTokens,
            server: conn.siloServer, apiKey: key, callbackBase: callbackBase
        )

        let (tasks, logger) = (body.tasks, req.logger)
        return UploadProgressResponse.make { reporter in
            for task in tasks {
                await reporter.start(task.taskId)
                let failure = await Self.send(task, with: sender, assetRoot: assetRoot)
                await reporter.result(PlexUploadResultDTO(
                    taskId: task.taskId, displayName: task.displayName, success: failure == nil, error: failure
                ))
            }
            let sent = await reporter.completed
            logger.info("Update Silo: \(sent) of \(tasks.count) asset(s) sent.")
            await reporter.done(overlayRemoved: false)
        }
    }

    /// Sends one image; returns what went wrong, or nil.
    private static func send(_ task: SiloTaskDTO, with sender: SiloArtworkSender, assetRoot: String) async -> String? {
        // The path comes from the browser: only files under the asset
        // folder may be sent anywhere.
        let path = URL(fileURLWithPath: task.filePath).standardizedFileURL.path
        guard path.hasPrefix(assetRoot + "/"), FileManager.default.fileExists(atPath: path) else {
            return "File is not under the asset folder or no longer exists."
        }
        guard let type = AssetType(rawValue: task.type) else {
            return "Unknown asset type '\(task.type)'."
        }
        do {
            try await sender.send(type: type, contentId: task.contentId, path: path)
            return nil
        } catch let error as SiloArtworkSender.SendError {
            return error.description
        } catch let error as SiloService.SiloError {
            return sender.message(for: error, type: type)
        } catch {
            return error.localizedDescription
        }
    }

    /// The base URL Silo uses to fetch title cards from this app: the
    /// SILO_CALLBACK_URL setting, else the address the browser used. A
    /// browser on localhost gives Silo nothing it can reach, so that is nil.
    static func callbackBase(req: Request, configured: String?) -> String? {
        if var c = configured?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty {
            while c.hasSuffix("/") { c.removeLast() }
            return c
        }
        guard let host = req.headers.first(name: .host), !host.isEmpty else { return nil }
        let bare = host.split(separator: ":").first.map(String.init)?.lowercased() ?? host
        if ["localhost", "127.0.0.1", "[::1]"].contains(bare) { return nil }
        let proto = req.headers.first(name: "X-Forwarded-Proto")?.lowercased() == "https" ? "https" : "http"
        return "\(proto)://\(host)"
    }
}

// MARK: - Public fetch route for Silo

struct SiloFetchController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        routes.get("silo-fetch", ":token", use: fetch)
    }

    @Sendable
    func fetch(req: Request) async throws -> Response {
        let state = try req.appStateOrAbort()
        guard let token = req.parameters.get("token"), token.count == 64,
              token.allSatisfy({ $0.isHexDigit }),
              let path = await state.siloFetchTokens.path(for: token) else {
            throw Abort(.notFound)
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let ext = (path as NSString).pathExtension.lowercased()
        let type = ext == "png" ? "image/png" : ext == "webp" ? "image/webp" : "image/jpeg"
        var headers = HTTPHeaders()
        headers.add(name: .contentType, value: type)
        headers.add(name: .cacheControl, value: "no-store")
        req.logger.debug("Silo fetched \((path as NSString).lastPathComponent).")
        return Response(status: .ok, headers: headers, body: .init(data: data))
    }
}
