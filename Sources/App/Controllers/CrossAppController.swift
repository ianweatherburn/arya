//
//  CrossAppController.swift
//  Arya
//
//  Links between Arya and Plex Unavailable Manager (PUM). Both apps
//  name a title by its Plex ratingKey(s):
//
//    GET /api/crossapp/plex-item/:ratingKey
//        PUM's "Artwork" link opens Arya at /?plex=<ratingKey>; this
//        tells the page which title that is (type, TMDB id, title, year).
//    GET /api/crossapp/plex-keys/:type/:tmdbId?title=&year=
//        "Check files" on a result: the title's ratingKeys in the mapped
//        standard and 4K libraries, for PUM's #item/<key>,<key> page.
//

import Vapor
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct PlexItemRefDTO: Content {
    /// "tv", "movie" or "collection".
    let mediaType: String
    let tmdbId: Int?
    let title: String
    let year: String
}

struct PlexKeysDTO: Content {
    /// Standard library first, then 4K. Empty when Plex has no copy.
    let ratingKeys: [String]
}

struct CrossAppController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        let x = routes.grouped("crossapp")
        x.get("plex-item", ":ratingKey", use: plexItem)
        x.get("plex-keys", ":type", ":tmdbId", use: plexKeys)
    }

    @Sendable
    func plexItem(req: Request) async throws -> PlexItemRefDTO {
        let state = try req.appStateOrAbort()
        guard let key = req.parameters.get("ratingKey"), !key.isEmpty, key.allSatisfy(\.isNumber) else {
            throw Abort(.badRequest, reason: "Invalid ratingKey.")
        }
        let conn = await state.connection()
        guard !conn.plexServer.isEmpty, !conn.plexToken.isEmpty else {
            throw Abort(.serviceUnavailable, reason: "Plex is not configured.")
        }
        let base = conn.plexServer.hasSuffix("/") ? String(conn.plexServer.dropLast()) : conn.plexServer
        guard let url = URL(string: "\(base)/library/metadata/\(key)?includeGuids=1&X-Plex-Token=\(conn.plexToken)") else {
            throw Abort(.badRequest)
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.asyncData(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 404 {
            throw Abort(.notFound, reason: "Plex has no item \(key).")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let container = json["MediaContainer"] as? [String: Any],
              let item = (container["Metadata"] as? [[String: Any]])?.first else {
            throw Abort(.badGateway, reason: "Unexpected response from Plex for item \(key).")
        }

        let mediaType: String
        switch item["type"] as? String {
        case "show": mediaType = "tv"
        case "movie": mediaType = "movie"
        case "collection": mediaType = "collection"
        default:
            throw Abort(.badRequest, reason: "Plex item \(key) is not a movie, show or collection.")
        }

        var tmdbId: Int?
        for g in item["Guid"] as? [[String: Any]] ?? [] {
            if let id = g["id"] as? String, id.hasPrefix("tmdb://") {
                tmdbId = Int(id.dropFirst("tmdb://".count))
                break
            }
        }
        let year: String
        if let y = item["year"] as? Int { year = String(y) } else { year = (item["year"] as? String) ?? "" }

        return PlexItemRefDTO(
            mediaType: mediaType, tmdbId: tmdbId,
            title: (item["title"] as? String) ?? "", year: year
        )
    }

    @Sendable
    func plexKeys(req: Request) async throws -> PlexKeysDTO {
        let state = try req.appStateOrAbort()
        guard let raw = req.parameters.get("type"), let mediaType = MediaType(rawValue: raw),
              mediaType != .collection else {
            throw Abort(.badRequest, reason: "Use tv or movie.")
        }
        guard let tmdbId = req.parameters.get("tmdbId", as: Int.self), tmdbId > 0 else {
            throw Abort(.badRequest, reason: "Invalid TMDB id.")
        }
        let title = req.query[String.self, at: "title"] ?? ""
        let year = req.query[String.self, at: "year"]

        let conn = await state.connection()
        let libs = await state.configStore.plexLibraries()
        let pair = mediaType == .tv ? (libs.shows, libs.shows4K) : (libs.movies, libs.movies4K)
        var sectionIds: [String] = []
        if !pair.0.sectionId.isEmpty { sectionIds.append(pair.0.sectionId) }
        if !pair.1.sectionId.isEmpty, pair.1.sectionId != pair.0.sectionId { sectionIds.append(pair.1.sectionId) }

        var keys: [String] = []
        for sectionId in sectionIds {
            // Same lookup as Update Plex: by title, narrowed to files carrying
            // {tmdb-ID}, preferring the item whose file exists.
            if let match = try? await state.plex.searchMedia(
                server: conn.plexServer, token: conn.plexToken, sectionId: sectionId,
                title: title, year: year, tmdbId: String(tmdbId), searchType: mediaType
            ), !keys.contains(match.ratingKey) {
                keys.append(match.ratingKey)
            }
        }
        return PlexKeysDTO(ratingKeys: keys)
    }
}
