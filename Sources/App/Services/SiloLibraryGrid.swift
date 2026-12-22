//
//  SiloLibraryGrid.swift
//  Arya
//
//  Silo's titles for the poster grid (see LibraryGridMerge.swift, which joins
//  them with Plex's).
//
//  - Movies and shows come from every enabled Silo library: Silo keeps one
//    catalog, so there is no library mapping. A movie is "HD" or "4K" by its
//    files; Silo lists no files for a show, so shows carry neither.
//  - Collections are the ones made in Silo, for libraries that hold video.
//  - Cached in memory and in <config dir>/library-cache-silo-<type>.json,
//    with the same age limit as Plex's lists.
//  - Silo hands out posters as signed links that expire. The list keeps the
//    link; `poster` asks Silo for a new one when it has run out.
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct SiloGridList: Codable, Sendable {
    static let currentSchema = 1
    let schema: Int
    let type: String
    /// The address read, so a list from another Silo server is never shown.
    let server: String
    let cachedAt: Double
    let items: [LibraryGridItem]
    /// { content or collection ID: signed poster link }
    let posters: [String: String]
}

actor SiloLibraryGrid {
    private let silo: SiloService
    private let cacheDirectory: URL
    private var memory: [String: SiloGridList] = [:]
    private var inFlight: [String: Task<SiloGridList, Error>] = [:]
    /// Links fetched after a listed one expired; dropped when the list is read again.
    private var renewed: [String: String] = [:]

    init(silo: SiloService, cacheDirectory: URL) {
        self.silo = silo
        self.cacheDirectory = cacheDirectory
    }

    /// The list for `type` ("tv", "movie" or "collection").
    func list(
        type: String, server: String, apiKey: String, maxAgeHours: Int, refresh: Bool
    ) async throws -> (list: SiloGridList, fromCache: Bool) {
        if !refresh, let cached = memory[type] ?? readCache(type),
           cached.schema == SiloGridList.currentSchema, cached.server == server, maxAgeHours > 0,
           Date().timeIntervalSince1970 - cached.cachedAt < Double(maxAgeHours) * 3600 {
            memory[type] = cached
            return (cached, true)
        }

        // Two devices opening the grid at once share one read.
        let flight = "\(server)|\(type)"
        if let running = inFlight[flight] { return (try await running.value, false) }
        let task = Task { [silo] in
            try await Self.read(silo: silo, type: type, server: server, apiKey: apiKey)
        }
        inFlight[flight] = task
        defer { inFlight[flight] = nil }

        let list = try await task.value
        memory[type] = list
        for id in list.posters.keys { renewed[id] = nil }
        writeCache(list)
        return (list, false)
    }

    // MARK: Posters

    /// A listed poster's image. `id` must be in a list already read, so this
    /// cannot be used to fetch anything else.
    func poster(id: String, server: String, apiKey: String) async throws -> (data: Data, contentType: String)? {
        guard let entry = ["movie", "tv", "collection"].lazy
            .compactMap({ self.loaded($0, server: server) })
            .first(where: { $0.posters[id] != nil }) else { return nil }

        if let link = renewed[id] ?? entry.posters[id], !Self.expired(link),
           let image = try await silo.image(server: server, link: link) {
            return image
        }
        guard let fresh = try await freshLink(id: id, type: entry.type, server: server, apiKey: apiKey) else { return nil }
        renewed[id] = fresh
        return try await silo.image(server: server, link: fresh)
    }

    private func loaded(_ type: String, server: String) -> SiloGridList? {
        if memory[type] == nil, let cached = readCache(type), cached.schema == SiloGridList.currentSchema {
            memory[type] = cached
        }
        return memory[type].flatMap { $0.server == server ? $0 : nil }
    }

    private func freshLink(id: String, type: String, server: String, apiKey: String) async throws -> String? {
        guard type == "collection" else {
            return try await silo.gridItem(server: server, apiKey: apiKey, contentId: id)?.posterURL
        }
        // Collections are listed all at once, so one read renews every link.
        let all = try await silo.collections(server: server, apiKey: apiKey)
        for c in all { if let link = c.posterURL, !link.isEmpty { renewed[c.id] = link } }
        return renewed[id]
    }

    /// Silo's own links say when they end (?exp=<epoch seconds>).
    static func expired(_ link: String) -> Bool {
        guard let exp = URLComponents(string: link)?.queryItems?.first(where: { $0.name == "exp" })?.value,
              let end = Double(exp) else { return false }
        return end <= Date().timeIntervalSince1970 + 5
    }

    // MARK: Cache file

    private func cacheURL(_ type: String) -> URL {
        cacheDirectory.appendingPathComponent("library-cache-silo-\(type).json")
    }

    private func readCache(_ type: String) -> SiloGridList? {
        guard let data = try? Data(contentsOf: cacheURL(type)) else { return nil }
        return try? JSONDecoder().decode(SiloGridList.self, from: data)
    }

    private func writeCache(_ list: SiloGridList) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: cacheURL(list.type), options: .atomic)
    }

    // MARK: Reading Silo

    private static func read(silo: SiloService, type: String, server: String, apiKey: String) async throws -> SiloGridList {
        let items: [LibraryGridItem]
        var posters: [String: String] = [:]

        if type == "collection" {
            let all = try await silo.videoCollections(server: server, apiKey: apiKey)
            for c in all { if let link = c.posterURL, !link.isEmpty { posters[c.id] = link } }
            items = all.map { c in
                LibraryGridItem(
                    id: "silo:\(c.id)", title: c.title, sortTitle: sortTitle(c.title), year: nil,
                    tmdbId: c.tmdbCollectionId, thumb: thumb(c.id, posters[c.id]), libs: [], ratingKeys: [],
                    addedAt: epoch(c.createdAt), released: nil, childCount: c.itemCount,
                    lastEpisodeAt: nil, episodeRank: nil, servers: [ScanServer.silo.rawValue]
                )
            }
        } else {
            let isShow = type == "tv"
            let rows = try await silo.gridItems(server: server, apiKey: apiKey, kind: isShow ? "series" : "movie")
            var lastEpisode: [String: Int] = [:]
            var rank: [String: Int] = [:]
            if isShow {
                // Both only refine the "episode added" order: without them a
                // show falls back to the date it was added itself.
                lastEpisode = await recentEpisodeDates(silo: silo, server: server, apiKey: apiKey)
                let order = (try? await silo.seriesByLatestEpisode(server: server, apiKey: apiKey)) ?? []
                for (i, id) in order.enumerated() where rank[id] == nil { rank[id] = i }
                lastEpisode = estimate(lastEpisode, order: order,
                                       added: Dictionary(rows.map { ($0.contentId, epoch($0.addedAt)) },
                                                         uniquingKeysWith: { a, _ in a }))
            }
            for r in rows { if let link = r.posterURL, !link.isEmpty { posters[r.contentId] = link } }
            items = rows.map { r in
                let title = r.title ?? r.contentId
                return LibraryGridItem(
                    id: "silo:\(r.contentId)", title: title, sortTitle: sortTitle(title), year: r.year,
                    tmdbId: r.tmdbId.flatMap { Int($0) }, thumb: thumb(r.contentId, posters[r.contentId]),
                    libs: resolutions(r.versions ?? []), ratingKeys: [],
                    addedAt: epoch(r.addedAt), released: r.releaseDate ?? r.firstAirDate, childCount: nil,
                    lastEpisodeAt: isShow ? lastEpisode[r.contentId] ?? epoch(r.addedAt) : nil,
                    episodeRank: rank[r.contentId], servers: [ScanServer.silo.rawValue]
                )
            }
        }
        return SiloGridList(schema: SiloGridList.currentSchema, type: type, server: server,
                            cachedAt: Date().timeIntervalSince1970, items: items, posters: posters)
    }

    /// { series ID: newest episode's added date }. Silo cannot list episodes
    /// newest first, so this reads those added in a recent period, and a
    /// shorter one when there are too many (a library just added, say).
    private static func recentEpisodeDates(silo: SiloService, server: String, apiKey: String) async -> [String: Int] {
        var dates: [String: Int] = [:]
        for days in [60, 14, 3] {
            let since = Date().addingTimeInterval(-Double(days) * 86_400)
            var cursor: String?
            var complete = false
            // 25 pages of 200: 5000 episodes, as for Plex.
            for _ in 0..<25 {
                guard let page = try? await silo.episodesAdded(
                    since: since, server: server, apiKey: apiKey, cursor: cursor) else { return dates }
                for e in page.items {
                    guard let show = e.seriesId, let added = epoch(e.addedAt) else { continue }
                    dates[show] = max(dates[show] ?? 0, added)
                }
                cursor = page.next
                if cursor == nil { complete = true; break }
            }
            if complete { break }
        }
        return dates
    }

    /// Shows outside the recent period get an estimate no later than the show
    /// above them in Silo's own newest-episode order (as for Plex).
    private static func estimate(_ dates: [String: Int], order: [String], added: [String: Int?]) -> [String: Int] {
        var out = dates
        var previous: Int?
        for id in order {
            var value = dates[id] ?? (added[id] ?? nil)
            if let p = previous { value = min(value ?? p, p) }
            if let value { out[id] = value; previous = value }
        }
        return out
    }

    /// "silo:<id>?<tag>": the tag changes with the artwork, so a browser may
    /// keep the picture. The signature in the link is left out of it.
    private static func thumb(_ id: String, _ link: String?) -> String? {
        guard let link else { return nil }
        let path = link.split(separator: "?", maxSplits: 1).first.map(String.init) ?? link
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325 // FNV-1a: stable across restarts
        for byte in path.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return "silo:\(id)?\(String(hash, radix: 36))"
    }

    private static func resolutions(_ versions: [SiloService.FileVersion]) -> [String] {
        let known = versions.compactMap { $0.resolution?.lowercased() }.filter { !$0.isEmpty }
        let isUHD: (String) -> Bool = { ["2160p", "4320p", "4k", "8k", "uhd"].contains($0) }
        var out: [String] = []
        if known.contains(where: { !isUHD($0) }) { out.append("HD") }
        if known.contains(where: isUHD) { out.append("4K") }
        return out
    }

    /// Silo has no sort title here: leave out a leading article, as Plex does.
    static func sortTitle(_ title: String) -> String {
        let t = title.lowercased()
        for article in ["the ", "a ", "an "] where t.hasPrefix(article) && t.count > article.count {
            return String(t.dropFirst(article.count))
        }
        return t
    }

    static func epoch(_ s: String?) -> Int? {
        guard let s, !s.isEmpty else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return Int(d.timeIntervalSince1970) }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s).map { Int($0.timeIntervalSince1970) }
    }
}
