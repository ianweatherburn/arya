//
//  SiloService.swift
//  Arya
//
//  Client for the Silo media server's v2 API (https://siloserver.org), used
//  by "Update Silo" to push the artwork saved on disk to Silo, and by the
//  poster grid to list Silo's titles.
//
//  Contract (Silo contracts/api/v2/openapi.json):
//    Auth            Authorization: Bearer <API key>. The artwork routes are
//                    admin routes, so the key's owner must be a Silo admin.
//    Item IDs        Deterministic: movie-tmdb-603, series-tmdb-1399,
//                    season-tmdb-1399-1, episode-tmdb-1399-1-5. A library
//                    matched by TVDB uses series-tvdb-..., so the series ID
//                    is looked up, and season/episode IDs are read from Silo
//                    rather than built.
//    Find item       GET  /admin/catalog/items?content_ids=<id>
//                    GET  /admin/catalog/items?type=series (fallback scan)
//    Seasons         GET  /catalog/series/{id}/seasons
//    Episodes        GET  /catalog/series/{id}/seasons/{n}/episodes
//                    Both are viewer routes and REQUIRE X-Profile-Id: the
//                    account's primary profile, read from GET /profiles.
//    Upload          POST /admin/items/{id}/images/upload   multipart
//                    type=poster|backdrop|logo, image=<bytes> (JPEG/PNG/WebP,
//                    max 10 MiB). Movies and series take all three slots;
//                    seasons take poster or backdrop. Not episodes.
//    Apply by URL    POST /admin/items/{id}/images/apply    JSON
//                    {original_url, type}. Silo downloads the URL itself.
//                    The only way to set an episode still (title card).
//
//    Collections     GET /admin/collections (all of them, not paged)
//                    PUT /admin/collections/{id}/poster | /backdrop
//                    multipart, image=<bytes>. No logo.
//    Posters         poster_url in the admin lists is a signed link that
//                    needs no key and expires.
//
//    Tags            PATCH /admin/items/{id}/metadata   JSON. genres and
//                    custom_tags replace the stored lists; locked_fields 2
//                    keeps a refresh off the genres. Custom tags are Silo's
//                    labels, stored in lower case.
//                    PUT / DELETE /admin/collections/{id}/items/{item_id}
//                    for manual collections, POST /admin/collections to
//                    create one.
//
//  Silo has no square-art slot, so square art is never sent.
//  Applying or uploading an image locks the item's artwork in Silo, so a
//  later metadata refresh does not replace it.
//

import Foundation
import Logging
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class SiloService: Sendable {
    private let logger: Logger

    /// Explicit per-request deadlines; see PlexService for why.
    private enum Timeout {
        static let metadata: TimeInterval = 30
        /// Silo caches the image and builds its size variants before it
        /// answers, so uploads get more room.
        static let upload: TimeInterval = 120
    }

    /// Silo refuses images over 10 MiB.
    static let maxImageBytes = 10 * 1024 * 1024

    init(logger: Logger) {
        self.logger = logger
    }

    // MARK: - Errors

    enum SiloError: Error, CustomStringConvertible {
        case notConfigured
        case badServerURL(String)
        case http(Int, String)
        case unreachable(String)
        case invalidResponse(String)

        var description: String {
            switch self {
            case .notConfigured:
                return "Silo is not configured: set SILO_SERVER and SILO_API_KEY in .env or in Settings."
            case .badServerURL(let s):
                return "Silo server URL '\(s)' is not a valid http(s) URL."
            case .http(401, _):
                return "Silo rejected the API key (401). Check SILO_API_KEY."
            case .http(403, let detail):
                return "Silo refused the request (403): the API key's account must be a Silo admin." +
                    (detail.isEmpty ? "" : " (\(detail))")
            case .http(let code, let detail):
                return "Silo returned HTTP \(code)" + (detail.isEmpty ? "." : ": \(detail)")
            case .unreachable(let msg):
                return "Could not reach Silo: \(msg)"
            case .invalidResponse(let msg):
                return "Unexpected response from Silo: \(msg)"
            }
        }
    }

    // MARK: - Models

    struct CatalogItem: Decodable, Sendable {
        let contentId: String
        let type: String?
        let title: String?
        let tmdbId: String?
        let year: Int?

        enum CodingKeys: String, CodingKey {
            case contentId = "content_id", type, title, tmdbId = "tmdb_id", year
        }

        /// "Title (Year)".
        var displayName: String {
            (title ?? contentId) + (year.map { " (\($0))" } ?? "")
        }
    }

    struct Season: Decodable, Sendable {
        let contentId: String
        let seasonNumber: Int

        enum CodingKeys: String, CodingKey {
            case contentId = "content_id", seasonNumber = "season_number"
        }
    }

    struct Episode: Decodable, Sendable {
        let contentId: String
        let seasonNumber: Int?
        let episodeNumber: Int

        enum CodingKeys: String, CodingKey {
            case contentId = "content_id", seasonNumber = "season_number", episodeNumber = "episode_number"
        }
    }

    private struct Page: Decodable {
        let hasMore: Bool?
        let nextCursor: String?
        enum CodingKeys: String, CodingKey { case hasMore = "has_more", nextCursor = "next_cursor" }
    }

    private struct ItemsPage<T: Decodable>: Decodable {
        let items: [T]
        let page: Page?
    }

    private struct Profile: Decodable {
        let id: String
        let isPrimary: Bool?
        enum CodingKeys: String, CodingKey { case id, isPrimary = "is_primary" }
    }

    struct Library: Decodable, Sendable {
        let id: String
        let name: String
        let type: String?
    }

    struct FileVersion: Decodable, Sendable {
        let resolution: String?
    }

    /// A catalog row with what the poster grid shows.
    struct GridItem: Decodable, Sendable {
        let contentId: String
        let title: String?
        let tmdbId: String?
        let year: Int?
        let addedAt: String?
        let releaseDate: String?
        let firstAirDate: String?
        let posterURL: String?
        let versions: [FileVersion]?
        /// Episodes only.
        let seriesId: String?

        enum CodingKeys: String, CodingKey {
            case contentId = "content_id", title, tmdbId = "tmdb_id", year, addedAt = "added_at"
            case releaseDate = "release_date", firstAirDate = "first_air_date", posterURL = "poster_url"
            case versions, seriesId = "series_id"
        }
    }

    struct Collection: Decodable, Sendable {
        let id: String
        let title: String
        let libraryId: String?
        let libraryIds: [String]?
        let itemCount: Int?
        let posterURL: String?
        let sourceURL: String?
        let createdAt: String?
        /// "manual", "smart" or the kind of list it is synced from.
        let collectionType: String?

        enum CodingKeys: String, CodingKey {
            case collectionType = "collection_type"
            case id, title, libraryId = "library_id", libraryIds = "library_ids", itemCount = "item_count"
            case posterURL = "poster_url", sourceURL = "source_url", createdAt = "created_at"
        }

        /// Set when Silo imported it from TMDB (tmdb://collection/<id>).
        var tmdbCollectionId: Int? {
            let prefix = "tmdb://collection/"
            guard let sourceURL, sourceURL.hasPrefix(prefix) else { return nil }
            return Int(sourceURL.dropFirst(prefix.count))
        }

        /// Only a manual collection takes titles by hand.
        var isManual: Bool { collectionType == "manual" }

        var libraries: [String] { libraryIds?.isEmpty == false ? libraryIds! : [libraryId].compactMap { $0 } }
    }

    /// The slots Silo's upload endpoint accepts.
    enum ImageSlot: String, Sendable {
        case poster, backdrop, logo
    }

    // MARK: - Connection test

    struct TestResult: Sendable {
        let libraries: Int
    }

    /// Checks the key works and is an admin key: lists the visible libraries,
    /// then reads one catalog row from an admin-only route.
    func test(server: String, apiKey: String) async throws -> TestResult {
        let (libData, _) = try await send(server: server, apiKey: apiKey, method: "GET",
                                          path: "/user/libraries", timeout: Timeout.metadata)
        let libs = (try? JSONDecoder().decode(ItemsPage<Library>.self, from: libData))?.items.count ?? 0
        _ = try await send(server: server, apiKey: apiKey, method: "GET",
                           path: "/admin/catalog/items", query: [("limit", "1")], timeout: Timeout.metadata)
        return TestResult(libraries: libs)
    }

    // MARK: - Libraries (full library scan)

    /// The enabled libraries the key's account can see. GET /user/libraries.
    func libraries(server: String, apiKey: String) async throws -> [Library] {
        let page: ItemsPage<Library> = try await getJSON(
            server: server, apiKey: apiKey, path: "/user/libraries")
        return page.items
    }

    /// One page (up to 200) of a library's movies or series, in content_id
    /// order, and the cursor for the next page (nil on the last one).
    func libraryPage(server: String, apiKey: String, libraryId: String, kind: String,
                     cursor: String?) async throws -> (items: [CatalogItem], next: String?) {
        var query: [(String, String)] = [("library_id", libraryId), ("type", kind), ("limit", "200")]
        if let cursor { query.append(("cursor", cursor)) }
        let page: ItemsPage<CatalogItem> = try await getJSON(
            server: server, apiKey: apiKey, path: "/admin/catalog/items", query: query)
        return (page.items, page.page?.hasMore == true ? page.page?.nextCursor : nil)
    }

    // MARK: - Poster grid

    private static let pageLimit = "200"

    /// Every movie or series in the enabled libraries.
    func gridItems(server: String, apiKey: String, kind: String) async throws -> [GridItem] {
        var out: [GridItem] = []
        var cursor: String?
        // 500 pages covers 100,000 titles.
        for _ in 0..<500 {
            var query: [(String, String)] = [("type", kind), ("limit", Self.pageLimit)]
            if let cursor { query.append(("cursor", cursor)) }
            let page: ItemsPage<GridItem> = try await getJSON(
                server: server, apiKey: apiKey, path: "/admin/catalog/items", query: query)
            out += page.items
            guard page.page?.hasMore == true, let next = page.page?.nextCursor else { break }
            cursor = next
        }
        return out
    }

    func gridItem(server: String, apiKey: String, contentId: String) async throws -> GridItem? {
        let page: ItemsPage<GridItem> = try await getJSON(
            server: server, apiKey: apiKey, path: "/admin/catalog/items",
            query: [("content_ids", contentId), ("limit", "1")])
        return page.items.first { $0.contentId == contentId }
    }

    /// One page of the episodes added since a date.
    func episodesAdded(since: Date, server: String, apiKey: String,
                       cursor: String?) async throws -> (items: [GridItem], next: String?) {
        var query: [(String, String)] = [
            ("type", "episode"), ("limit", Self.pageLimit),
            ("added_after", ISO8601DateFormatter().string(from: since))
        ]
        if let cursor { query.append(("cursor", cursor)) }
        let page: ItemsPage<GridItem> = try await getJSON(
            server: server, apiKey: apiKey, path: "/admin/catalog/items", query: query)
        return (page.items, page.page?.hasMore == true ? page.page?.nextCursor : nil)
    }

    /// Series IDs, the one with the newest episode first.
    func seriesByLatestEpisode(server: String, apiKey: String) async throws -> [String] {
        let profile = try await primaryProfileId(server: server, apiKey: apiKey)
        var out: [String] = []
        var cursor: String?
        for _ in 0..<250 {
            var query: [(String, String)] = [
                ("type", "series"), ("sort", "-latest_episode_added"), ("skip_total", "true"), ("limit", Self.pageLimit)
            ]
            if let cursor { query.append(("cursor", cursor)) }
            let page: ItemsPage<CatalogItem> = try await getJSON(
                server: server, apiKey: apiKey, path: "/catalog", query: query,
                headers: [("X-Profile-Id", profile)])
            out += page.items.map(\.contentId)
            guard page.page?.hasMore == true, let next = page.page?.nextCursor else { break }
            cursor = next
        }
        return out
    }

    /// The image behind a poster_url: a path on the Silo server, or a full
    /// address when Silo keeps artwork elsewhere. The link carries its own
    /// signature, so the API key is not sent. nil when it no longer works.
    func image(server: String, link: String) async throws -> (data: Data, contentType: String)? {
        var base = server.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: link.hasPrefix("/") ? base + link : link),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        var request = URLRequest(url: url, timeoutInterval: Timeout.metadata)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.asyncData(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, !data.isEmpty else { return nil }
        let type = (http.allHeaderFields["Content-Type"] as? String) ?? "image/jpeg"
        guard type.lowercased().hasPrefix("image/") else { return nil }
        return (data, type)
    }

    // MARK: - Collections

    func collections(server: String, apiKey: String) async throws -> [Collection] {
        let page: ItemsPage<Collection> = try await getJSON(
            server: server, apiKey: apiKey, path: "/admin/collections")
        return page.items
    }

    /// Collections of libraries that can hold movies or shows.
    func videoCollections(server: String, apiKey: String) async throws -> [Collection] {
        let all = try await collections(server: server, apiKey: apiKey)
        let other = Set(((try? await libraries(server: server, apiKey: apiKey)) ?? []).filter { lib in
            let type = lib.type?.lowercased() ?? ""
            return ["book", "manga", "podcast", "music"].contains { type.contains($0) }
        }.map(\.id))
        return all.filter { c in c.libraries.isEmpty || !c.libraries.allSatisfy(other.contains) }
    }

    /// The Silo collections that are this TMDB collection: those imported from
    /// it, else those with exactly its name (with or without " Collection").
    /// Silo can hold one per library, so there may be several.
    func findCollections(server: String, apiKey: String, tmdbId: Int, name: String) async throws -> [Collection] {
        let all = try await videoCollections(server: server, apiKey: apiKey)
        let imported = all.filter { $0.tmdbCollectionId == tmdbId }
        if !imported.isEmpty { return imported }
        let wanted = LibraryGridMerge.collectionName(name)
        return all.filter { $0.tmdbCollectionId == nil && LibraryGridMerge.collectionName($0.title) == wanted }
    }

    // MARK: - Tags (genres, collections, custom tags)

    /// A movie or series with the tags the tag editor changes.
    struct TagItem: Sendable {
        let contentId: String
        let genres: [String]
        /// nil when this Silo has no custom tags (an older version).
        let customTags: [String]?
        let lockedFields: [Int]
        let libraryIds: [String]
        /// Server collections that hold the title. Smart ones are not listed.
        let collections: [Collection]

        var tags: TagSet {
            TagSet(genres: genres, collections: TagSet.unique(collections.map(\.title)), labels: customTags ?? [])
        }
    }

    private struct TagRow: Decodable {
        let contentId: String
        let genres: [String]?
        let libraryIds: [String]?
        enum CodingKeys: String, CodingKey { case contentId = "content_id", genres, libraryIds = "library_ids" }
    }

    private struct TagDetail: Decodable {
        let genres: [String]?
        let customTags: [String]?
        let lockedFields: [Int]?
        enum CodingKeys: String, CodingKey { case genres, customTags = "custom_tags", lockedFields = "locked_fields" }
    }

    private struct CollectionCard: Decodable {
        let id: String
        let source: String?
    }

    /// MetadataField "genres" in Silo's locked_fields.
    private static let genresLock = 2

    /// `all`: every admin collection, which says which ones are manual.
    func tagItem(server: String, apiKey: String, profileId: String, contentId: String,
                 all: [Collection]) async throws -> TagItem? {
        let headers = [("X-Profile-Id", profileId)]
        let id = Self.pathSegment(contentId)
        let page: ItemsPage<TagRow> = try await getJSON(
            server: server, apiKey: apiKey, path: "/admin/catalog/items",
            query: [("content_ids", contentId), ("limit", "1")])
        guard let row = page.items.first(where: { $0.contentId == contentId }) else { return nil }
        let detail: TagDetail = try await getJSON(
            server: server, apiKey: apiKey, path: "/catalog/items/\(id)", headers: headers)
        let cards: ItemsPage<CollectionCard> = try await getJSON(
            server: server, apiKey: apiKey, path: "/catalog/items/\(id)/collections", headers: headers)
        let ids = Set(cards.items.filter { $0.source != "user" }.map(\.id))
        return TagItem(
            // The row has the stored genres; the detail page may translate them.
            contentId: contentId, genres: row.genres ?? detail.genres ?? [],
            customTags: detail.customTags, lockedFields: detail.lockedFields ?? [],
            libraryIds: row.libraryIds ?? [], collections: all.filter { ids.contains($0.id) })
    }

    /// Replaces the genres and/or custom tags. nil leaves a list as it is.
    func setTags(server: String, apiKey: String, item: TagItem, genres: [String]?, customTags: [String]?) async throws {
        var body: [String: Any] = [:]
        if let genres {
            body["genres"] = genres
            body["locked_fields"] = Array(Set(item.lockedFields + [Self.genresLock])).sorted()
        }
        if let customTags { body["custom_tags"] = customTags }
        guard !body.isEmpty else { return }
        try await sendJSON(server: server, apiKey: apiKey, method: "PATCH",
                           path: "/admin/items/\(Self.pathSegment(item.contentId))/metadata", body: body)
    }

    func addToCollection(server: String, apiKey: String, collection: Collection, contentId: String) async throws {
        try await sendJSON(server: server, apiKey: apiKey, method: "PUT",
                           path: Self.memberPath(collection.id, contentId),
                           body: ["position": collection.itemCount ?? 0])
    }

    func removeFromCollection(server: String, apiKey: String, collectionId: String, contentId: String) async throws {
        try await send(server: server, apiKey: apiKey, method: "DELETE",
                       path: Self.memberPath(collectionId, contentId), timeout: Timeout.metadata)
    }

    func createCollection(server: String, apiKey: String, title: String, libraryIds: [String]) async throws -> Collection {
        let data = try await sendJSON(
            server: server, apiKey: apiKey, method: "POST", path: "/admin/collections",
            body: ["title": title, "library_ids": libraryIds, "collection_type": "manual"])
        do {
            return try JSONDecoder().decode(Collection.self, from: data)
        } catch {
            throw SiloError.invalidResponse("/admin/collections: \(error)")
        }
    }

    /// The tags in use, for suggestions. A list Silo does not give is empty.
    func tagsInUse(server: String, apiKey: String, isMovie: Bool) async -> TagSet {
        struct Filters: Decodable { let genres: [String]? }
        struct Tag: Decodable { let tag: String }
        guard let profile = try? await primaryProfileId(server: server, apiKey: apiKey) else { return TagSet() }
        let headers = [("X-Profile-Id", profile)]
        async let filters: Filters? = try? getJSON(
            server: server, apiKey: apiKey, path: "/catalog/filters",
            query: [("type", isMovie ? "movie" : "series"), ("skip_technical", "true")], headers: headers)
        async let tags: ItemsPage<Tag>? = try? getJSON(
            server: server, apiKey: apiKey, path: "/catalog/custom-tags", headers: headers)
        async let collections = try? videoCollections(server: server, apiKey: apiKey)
        return TagSet(genres: await filters?.genres ?? [],
                      collections: (await collections ?? []).filter(\.isManual).map(\.title),
                      labels: (await tags?.items ?? []).map(\.tag))
    }

    private static func memberPath(_ collectionId: String, _ contentId: String) -> String {
        "/admin/collections/\(pathSegment(collectionId))/items/\(pathSegment(contentId))"
    }

    @discardableResult
    private func sendJSON(server: String, apiKey: String, method: String, path: String,
                          body: [String: Any]) async throws -> Data {
        try await send(server: server, apiKey: apiKey, method: method, path: path,
                       body: try JSONSerialization.data(withJSONObject: body),
                       contentType: "application/json", timeout: Timeout.metadata).0
    }

    // MARK: - Lookup

    /// Finds a movie or series by TMDB id. Tries the deterministic TMDB
    /// content ID first, then pages the catalog for a row whose tmdb_id
    /// matches (a library matched by TVDB or IMDb uses another ID scheme).
    /// Failing that, the one title without a TMDB id that has exactly this
    /// title and year, the same rule the poster grid joins the servers by.
    func findItem(server: String, apiKey: String, tmdbId: Int, isMovie: Bool,
                  title: String, year: String) async throws -> CatalogItem? {
        let kind = isMovie ? "movie" : "series"
        let direct = "\(kind)-tmdb-\(tmdbId)"
        let first: ItemsPage<CatalogItem> = try await getJSON(
            server: server, apiKey: apiKey, path: "/admin/catalog/items",
            query: [("content_ids", direct), ("limit", "1")]
        )
        if let hit = first.items.first(where: { $0.contentId == direct }) { return hit }

        logger.debug("Silo: \(direct) not found; scanning the \(kind) catalog for tmdb_id \(tmdbId).")
        let wanted = String(tmdbId)
        let rows = try await catalog(server: server, apiKey: apiKey, isMovie: isMovie, until: { $0.tmdbId == wanted })
        if let hit = rows.last, hit.tmdbId == wanted { return hit }
        return SiloTitleMatch.unidentified(title: title, year: year, in: rows)
    }

    /// Every movie or series in Silo's catalog. With `until`, reading stops at
    /// the first row it accepts, which is then the last one returned.
    func catalog(server: String, apiKey: String, isMovie: Bool,
                 until: (CatalogItem) -> Bool = { _ in false }) async throws -> [CatalogItem] {
        var rows: [CatalogItem] = []
        var cursor: String?
        // 200 per page; 250 pages covers 50,000 titles.
        for _ in 0..<250 {
            var query: [(String, String)] = [("type", isMovie ? "movie" : "series"), ("limit", "200")]
            if let cursor { query.append(("cursor", cursor)) }
            let page: ItemsPage<CatalogItem> = try await getJSON(
                server: server, apiKey: apiKey, path: "/admin/catalog/items", query: query
            )
            if let i = page.items.firstIndex(where: until) {
                rows += page.items[...i]
                return rows
            }
            rows += page.items
            guard page.page?.hasMore == true, let next = page.page?.nextCursor else { break }
            cursor = next
        }
        return rows
    }

    /// The key owner's primary (household parent) profile, which Silo's
    /// viewer routes need in X-Profile-Id. Falls back to the first profile.
    func primaryProfileId(server: String, apiKey: String) async throws -> String {
        let page: ItemsPage<Profile> = try await getJSON(server: server, apiKey: apiKey, path: "/profiles")
        guard let profile = page.items.first(where: { $0.isPrimary == true }) ?? page.items.first else {
            throw SiloError.invalidResponse("the API key's account has no profiles.")
        }
        return profile.id
    }

    func seasons(server: String, apiKey: String, profileId: String, seriesId: String) async throws -> [Season] {
        let page: ItemsPage<Season> = try await getJSON(
            server: server, apiKey: apiKey,
            path: "/catalog/series/\(Self.pathSegment(seriesId))/seasons",
            query: [("include_artwork", "false")],
            headers: [("X-Profile-Id", profileId)]
        )
        return page.items
    }

    func episodes(server: String, apiKey: String, profileId: String,
                  seriesId: String, season: Int) async throws -> [Episode] {
        let page: ItemsPage<Episode> = try await getJSON(
            server: server, apiKey: apiKey,
            path: "/catalog/series/\(Self.pathSegment(seriesId))/seasons/\(season)/episodes",
            headers: [("X-Profile-Id", profileId)]
        )
        return page.items
    }

    // MARK: - Artwork

    /// Uploads an image file into a movie, series or season slot.
    func uploadImage(server: String, apiKey: String, contentId: String,
                     slot: ImageSlot, filePath: String) async throws {
        try await sendImage(
            server: server, apiKey: apiKey, method: "POST",
            path: "/admin/items/\(Self.pathSegment(contentId))/images/upload",
            fields: [("type", slot.rawValue)], filePath: filePath)
    }

    /// Uploads an image file as a collection's poster or backdrop.
    func uploadCollectionImage(server: String, apiKey: String, collectionId: String,
                               slot: ImageSlot, filePath: String) async throws {
        try await sendImage(
            server: server, apiKey: apiKey, method: "PUT",
            path: "/admin/collections/\(Self.pathSegment(collectionId))/\(slot.rawValue)",
            fields: [], filePath: filePath)
    }

    private func sendImage(server: String, apiKey: String, method: String, path: String,
                           fields: [(String, String)], filePath: String) async throws {
        let url = URL(fileURLWithPath: filePath)
        let data = try Data(contentsOf: url)
        guard data.count <= Self.maxImageBytes else {
            throw SiloError.invalidResponse(
                "\(url.lastPathComponent) is \(data.count / 1_048_576) MiB; Silo accepts at most 10 MiB.")
        }
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        func line(_ s: String) { body.append(Data((s + "\r\n").utf8)) }
        for (name, value) in fields {
            line("--\(boundary)")
            line("Content-Disposition: form-data; name=\"\(name)\"")
            line("Content-Type: text/plain")
            line("")
            line(value)
        }
        line("--\(boundary)")
        let safeName = url.lastPathComponent.replacingOccurrences(of: "\"", with: "")
        line("Content-Disposition: form-data; name=\"image\"; filename=\"\(safeName)\"")
        line("Content-Type: \(Self.mimeType(for: url))")
        line("")
        body.append(data)
        body.append(Data("\r\n".utf8))
        line("--\(boundary)--")

        _ = try await send(
            server: server, apiKey: apiKey, method: method, path: path,
            body: body, contentType: "multipart/form-data; boundary=\(boundary)",
            timeout: Timeout.upload
        )
    }

    /// Asks Silo to download an image from a URL into an item. Used for
    /// episode stills (title cards), which cannot be uploaded.
    func applyImage(server: String, apiKey: String, contentId: String,
                    type: String, imageURL: String) async throws {
        let payload = try JSONSerialization.data(withJSONObject: ["original_url": imageURL, "type": type])
        _ = try await send(
            server: server, apiKey: apiKey, method: "POST",
            path: "/admin/items/\(Self.pathSegment(contentId))/images/apply",
            body: payload, contentType: "application/json",
            timeout: Timeout.upload
        )
    }

    // MARK: - HTTP

    private func getJSON<T: Decodable>(server: String, apiKey: String, path: String,
                                       query: [(String, String)] = [],
                                       headers: [(String, String)] = []) async throws -> T {
        let (data, _) = try await send(server: server, apiKey: apiKey, method: "GET",
                                       path: path, query: query, headers: headers,
                                       timeout: Timeout.metadata)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw SiloError.invalidResponse("\(path): \(error)")
        }
    }

    @discardableResult
    private func send(
        server: String, apiKey: String, method: String, path: String,
        query: [(String, String)] = [], headers: [(String, String)] = [],
        body: Data? = nil, contentType: String? = nil,
        timeout: TimeInterval
    ) async throws -> (Data, HTTPURLResponse) {
        guard !apiKey.isEmpty else { throw SiloError.notConfigured }
        var base = server.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard var components = URLComponents(string: base + "/api/v2" + path),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw SiloError.badServerURL(server)
        }
        if !query.isEmpty {
            components.percentEncodedQueryItems = query.map {
                URLQueryItem(name: $0.0, value: Self.queryEncode($0.1))
            }
        }
        guard let url = components.url else { throw SiloError.badServerURL(server) }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = body

        logger.debug("Silo \(method) \(path)")
        let result: (Data, URLResponse)
        do {
            result = try await URLSession.shared.asyncData(for: request)
        } catch {
            throw SiloError.unreachable(error.localizedDescription)
        }
        let (data, response) = result
        guard let http = response as? HTTPURLResponse else {
            throw SiloError.invalidResponse("not an HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SiloError.http(http.statusCode, Self.problemDetail(data))
        }
        return (data, http)
    }

    /// Silo errors are RFC 9457 problem bodies; prefer detail, then title.
    private static func problemDetail(_ data: Data) -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return String(data: data.prefix(200), encoding: .utf8) ?? ""
        }
        var parts: [String] = []
        if let d = obj["detail"] as? String, !d.isEmpty { parts.append(d) }
        else if let t = obj["title"] as? String, !t.isEmpty { parts.append(t) }
        if let errs = obj["errors"] as? [[String: Any]] {
            parts += errs.compactMap { $0["message"] as? String }.prefix(3)
        }
        return parts.joined(separator: " ")
    }

    private static func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "png": return "image/png"
        case "webp": return "image/webp"
        default: return "image/jpeg"
        }
    }

    /// Content IDs are [a-z0-9-] by Silo's contract, but encode anyway.
    private static func pathSegment(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s
    }

    private static func queryEncode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s
    }
}

// MARK: - Title-card fetch tokens

/// Silo cannot accept an uploaded episode still; it only downloads one from a
/// URL. For each title card the app registers the file under a random token
/// for the length of that one Silo call, Silo fetches
/// GET /silo-fetch/<token> (public, see SiloFetchController), and the token is
/// removed as soon as the call returns. A token names one file, is 256 bits
/// of randomness, and lives for seconds, so the public route exposes nothing
/// that is not about to be sent to Silo anyway.
actor SiloFetchTokens {
    private struct Entry {
        let path: String
        let expires: Date
    }
    private var entries: [String: Entry] = [:]

    func register(path: String, ttl: TimeInterval = 300) -> String {
        purge()
        var bytes = [UInt8](repeating: 0, count: 32)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        entries[token] = Entry(path: path, expires: Date().addingTimeInterval(ttl))
        return token
    }

    func path(for token: String) -> String? {
        purge()
        return entries[token]?.path
    }

    func remove(_ token: String) {
        entries[token] = nil
    }

    private func purge() {
        let now = Date()
        entries = entries.filter { $0.value.expires > now }
    }
}
