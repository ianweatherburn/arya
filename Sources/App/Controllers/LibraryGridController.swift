//
//  LibraryGridController.swift
//  Arya
//
//  The poster grid shown while the search box is empty (see
//  PlexLibraryGrid.swift):
//
//    GET /api/library/:type[?refresh=1]   titles of the mapped HD + 4K
//                                         libraries; type = tv | movie | collection
//    GET /api/library-poster?src=&w=&h=   a Plex poster, resized by Plex
//                                         (the token stays on the server)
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
    /// The "library cache hours" setting, so the UI can say when it re-reads.
    let maxAgeHours: Int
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

        let libs = await state.configStore.plexLibraries()
        var sections: [PlexLibraryGrid.Section] = []
        // Collections live in the movie libraries.
        let pair = type == "tv" ? (libs.shows, libs.shows4K) : (libs.movies, libs.movies4K)
        if !pair.0.sectionId.isEmpty { sections.append(.init(id: pair.0.sectionId, isUHD: false)) }
        if !pair.1.sectionId.isEmpty, pair.1.sectionId != pair.0.sectionId {
            sections.append(.init(id: pair.1.sectionId, isUHD: true))
        }

        let conn = await state.connection()
        let prefs = await state.configStore.preferences()
        do {
            let result = try await state.libraryGrid.list(
                type: type, sections: sections, server: conn.plexServer, token: conn.plexToken,
                maxAgeHours: prefs.libraryCacheHours, refresh: refresh
            )
            return LibraryGridDTO(
                type: type, cachedAt: result.list.cachedAt, fromCache: result.fromCache,
                maxAgeHours: prefs.libraryCacheHours, items: result.list.items
            )
        } catch let error as LibraryGridError {
            throw Abort(.badGateway, reason: error.description)
        }
    }

    /// Plex resizes the poster (/photo/:/transcode). The poster path carries
    /// a timestamp that changes with the artwork, so the browser may keep it.
    @Sendable
    func poster(req: Request) async throws -> Response {
        let state = try req.appStateOrAbort()
        guard let src = req.query[String.self, at: "src"],
              src.hasPrefix("/library/"), !src.contains(".."), !src.contains("://") else {
            throw Abort(.badRequest, reason: "Invalid poster path.")
        }
        let w = min(max(req.query[Int.self, at: "w"] ?? 240, 40), 1000)
        let h = min(max(req.query[Int.self, at: "h"] ?? 360, 40), 1500)

        let conn = await state.connection()
        guard !conn.plexServer.isEmpty, !conn.plexToken.isEmpty else {
            throw Abort(.serviceUnavailable, reason: "Plex is not configured.")
        }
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

        var headers = HTTPHeaders()
        headers.add(name: .contentType, value: (http.allHeaderFields["Content-Type"] as? String) ?? "image/jpeg")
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
