//
//  LibraryGridController.swift
//  Arya
//
//  The poster grid shown while the search box is empty (see
//  PlexLibraryGrid.swift, SiloLibraryGrid.swift and LibraryGridMerge.swift):
//
//    GET /api/library/:type               titles of the mapped Plex
//                                         libraries and of Silo; type = tv | movie | collection
//        ?refresh=1                       read the servers now
//        ?cached=1                        whatever is cached, however old
//    GET /api/library-poster?src=&w=&h=   a poster from Plex (resized by
//                                         Plex) or Silo; keys and tokens
//                                         stay on the server
//    GET /api/tmdb/:type/:id              one TMDB title as a search result,
//                                         for a poster tap
//

import Vapor
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct LibraryGridDTO: Content {
    let type: String
    let cachedAt: Double
    let fromCache: Bool
    /// Seconds since `cachedAt` by this server's clock, so the UI can tell
    /// when a refresh is due even if the device's clock is wrong.
    let ageSeconds: Double
    /// The servers these titles were read from ("plex", "silo").
    let servers: [String]
    /// A configured server that could not be read; its titles are missing.
    let warnings: [String]
    let items: [LibraryGridItem]
}

extension LibraryGridItem: Content {}

struct LibraryGridController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        routes.get("library", ":type", use: list)
        routes.get("library-poster", use: poster)
        routes.get("tmdb", ":type", ":id", use: tmdbTitle)
    }

    @Sendable
    func list(req: Request) async throws -> LibraryGridDTO {
        let state = try req.appStateOrAbort()
        guard let type = req.parameters.get("type"), ["tv", "movie", "collection"].contains(type) else {
            throw Abort(.badRequest, reason: "Invalid type. Use tv, movie or collection.")
        }
        let refresh = (req.query[String.self, at: "refresh"] ?? "") == "1"

        let conn = await state.connection()
        let cached = (req.query[String.self, at: "cached"] ?? "") == "1"
        let minutes = await state.configStore.preferences().gridRefreshMinutes
        let maxAge: TimeInterval = cached || minutes == 0 ? .infinity : TimeInterval(minutes) * 60

        // Both servers at once. One failing still shows the other's titles.
        async let plexRead = conn.plexConfigured
            ? Self.attempt { try await Self.plexItems(state, conn, type: type, maxAge: maxAge, refresh: refresh) } : nil
        async let siloRead = conn.siloConfigured
            ? Self.attempt { try await Self.siloItems(state, conn, type: type, maxAge: maxAge, refresh: refresh) } : nil
        let reads = [(ScanServer.plex, await plexRead), (ScanServer.silo, await siloRead)]

        var lists: [ScanServer: ServerList] = [:]
        var problems: [String] = []
        for (server, read) in reads {
            switch read {
            case .success(let list): lists[server] = list
            case .failure(let error):
                req.logger.warning("Poster grid: \(server.displayName) (\(type)): \(error)")
                problems.append(Self.describe(error, server))
            case nil: break
            }
        }
        guard !lists.isEmpty else {
            throw Abort(.badGateway, reason: problems.isEmpty
                ? "No media server is configured (Settings > Connections)." : problems.joined(separator: " "))
        }
        let cachedAt = lists.values.map(\.cachedAt).min() ?? 0
        return LibraryGridDTO(
            type: type,
            cachedAt: cachedAt,
            fromCache: lists.values.allSatisfy(\.fromCache),
            ageSeconds: max(0, Date().timeIntervalSince1970 - cachedAt),
            servers: ScanServer.allCases.filter { lists[$0] != nil }.map(\.rawValue),
            warnings: problems,
            items: LibraryGridMerge.merge(
                plex: lists[.plex]?.items ?? [], silo: lists[.silo]?.items ?? [], isCollection: type == "collection")
        )
    }

    // MARK: - Reading each server

    private struct ServerList: Sendable {
        let items: [LibraryGridItem]
        let cachedAt: Double
        let fromCache: Bool
    }

    private static func attempt(_ read: @Sendable () async throws -> ServerList) async -> Result<ServerList, Error>? {
        do { return .success(try await read()) } catch { return .failure(error) }
    }

    private static func plexItems(_ state: AppState, _ conn: EffectiveConnection, type: String,
                                  maxAge: TimeInterval, refresh: Bool) async throws -> ServerList {
        let libs = await state.configStore.plexLibraries()
        var sections: [PlexLibraryGrid.Section] = []
        // Collections live in the movie libraries.
        let pair = type == "tv" ? (libs.shows, libs.shows4K) : (libs.movies, libs.movies4K)
        if !pair.0.sectionId.isEmpty { sections.append(.init(id: pair.0.sectionId, isUHD: false)) }
        if !pair.1.sectionId.isEmpty, pair.1.sectionId != pair.0.sectionId {
            sections.append(.init(id: pair.1.sectionId, isUHD: true))
        }
        let r = try await state.libraryGrid.list(
            type: type, sections: sections, server: conn.plexServer, token: conn.plexToken,
            maxAge: maxAge, refresh: refresh)
        return ServerList(items: r.list.items, cachedAt: r.list.cachedAt, fromCache: r.fromCache)
    }

    private static func siloItems(_ state: AppState, _ conn: EffectiveConnection, type: String,
                                  maxAge: TimeInterval, refresh: Bool) async throws -> ServerList {
        let r = try await state.siloGrid.list(
            type: type, server: conn.siloServer, apiKey: conn.siloAPIKey ?? "",
            maxAge: maxAge, refresh: refresh)
        return ServerList(items: r.list.items, cachedAt: r.list.cachedAt, fromCache: r.fromCache)
    }

    /// Never the raw error for Plex: a URLError can carry the address with
    /// the token in it.
    private static func describe(_ error: Error, _ server: ScanServer) -> String {
        let text = (error as? LibraryGridError)?.description ?? (error as? SiloService.SiloError)?.description
            ?? "Could not reach \(server.displayName)."
        return text.hasSuffix(".") ? text : text + "."
    }

    // MARK: - Posters

    /// Plex resizes the poster (/photo/:/transcode). The poster path carries
    /// a timestamp that changes with the artwork, so the browser may keep it.
    @Sendable
    func poster(req: Request) async throws -> Response {
        let state = try req.appStateOrAbort()
        guard let src = req.query[String.self, at: "src"],
              !src.contains(".."), !src.contains("://") else {
            throw Abort(.badRequest, reason: "Invalid poster path.")
        }
        if src.hasPrefix("silo:") { return try await siloPoster(state, src) }
        guard src.hasPrefix("/library/") else {
            throw Abort(.badRequest, reason: "Invalid poster path.")
        }
        let w = min(max(req.query[Int.self, at: "w"] ?? 240, 40), 1000)
        let h = min(max(req.query[Int.self, at: "h"] ?? 360, 40), 1500)

        let conn = await state.connection()
        try conn.requirePlex()
        let base = conn.plexServer.hasSuffix("/") ? String(conn.plexServer.dropLast()) : conn.plexServer
        let urlString = "\(base)/photo/:/transcode?width=\(w)&height=\(h)&minSize=1&upscale=1"
            + "&url=\(src.percentEncodedQueryValue)&X-Plex-Token=\(conn.plexToken)"
        guard let url = URL(string: urlString) else { throw Abort(.badRequest) }

        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("image/jpeg, image/*", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.asyncData(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, !data.isEmpty else {
            throw Abort(.notFound)
        }
        return Self.image(data, (http.allHeaderFields["Content-Type"] as? String) ?? "image/jpeg")
    }

    /// "silo:<id>?<tag>". Silo has sized the poster for a card already.
    private func siloPoster(_ state: AppState, _ src: String) async throws -> Response {
        let conn = await state.connection()
        guard let key = conn.siloAPIKey else {
            throw Abort(.unprocessableEntity, reason: "Silo is not configured.")
        }
        let id = String(src.dropFirst("silo:".count).prefix { $0 != "?" })
        guard let image = try? await state.siloGrid.poster(id: id, server: conn.siloServer, apiKey: key) else {
            throw Abort(.notFound)
        }
        return Self.image(image.data, image.contentType)
    }

    private static func image(_ data: Data, _ contentType: String) -> Response {
        var headers = HTTPHeaders()
        headers.add(name: .contentType, value: contentType)
        headers.add(name: .cacheControl, value: "private, max-age=604800")
        return Response(status: .ok, headers: headers, body: .init(data: data))
    }

    @Sendable
    func tmdbTitle(req: Request) async throws -> SearchResultDTO {
        let state = try req.appStateOrAbort()
        guard let raw = req.parameters.get("type"), let mediaType = MediaType(rawValue: raw) else {
            throw Abort(.badRequest, reason: "Invalid media type.")
        }
        guard let id = req.parameters.get("id", as: Int.self), id > 0 else {
            throw Abort(.badRequest, reason: "Invalid TMDB id.")
        }
        let conn = await state.connection()
        do {
            let item = try await state.tmdb.details(id: id, mediaType: mediaType, apiKey: conn.tmdbAPIKey)
            return SearchResultDTO(from: item, mediaType: mediaType)
        } catch let error as URLError where error.code == .fileDoesNotExist {
            throw Abort(.notFound, reason: "TMDB has no \(mediaType.rawValue) with id \(id).")
        }
    }
}
