//
//  PlexLibraryGrid.swift
//  Arya
//
//  Plex's titles for the poster grid shown while the search box is empty
//  (modelled on Plex Unavailable Manager's Search grid). Silo's come from
//  SiloLibraryGrid.swift; LibraryGridMerge.swift joins the two.
//
//  - One list per type: tv (shows), movie (movies), collection.
//  - Read from the mapped standard and 4K libraries (Settings > Libraries).
//    The same title in both is one entry with libs ["HD", "4K"]: movies and
//    shows are matched by Plex's own guid (plex://...), collections by name.
//  - Cached in memory and in <config dir>/library-cache-<type>.json, shared
//    by every device and kept across restarts. Read from Plex again when
//    asked (refresh), when older than the "library cache hours" setting
//    (0 = every time) or when the library mapping changed.
//  - Shows carry `lastEpisodeAt` / `episodeRank` for the "last episode
//    added" order, worked out the same way as PUM: Plex lists shows in
//    episode.addedAt order (the rank), and the newest 5000 episodes give
//    exact dates; shows outside that window get an estimate that keeps
//    Plex's order.
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct LibraryGridItem: Codable, Sendable {
    /// Stable across reads: the Plex guid, or "rk:<ratingKey>" when the title
    /// has none, "c:<name>" for a collection, or "silo:<id>" for a title that
    /// only Silo has.
    let id: String
    let title: String
    /// Plex's sort title, lower-cased ("the office" files under "office").
    let sortTitle: String
    let year: Int?
    /// From the item's Guid list (tmdb://123); nil for unmatched titles and
    /// for collections, which Plex does not tie to TMDB.
    let tmdbId: Int?
    /// Plex image path for the poster (/library/metadata/<key>/thumb/<ts>),
    /// or "silo:<id>?<tag>" for one from Silo.
    let thumb: String?
    /// "HD", "4K" or both. Empty when not known (Silo shows and collections).
    let libs: [String]
    let ratingKeys: [String]
    /// When the title was added to Plex (epoch seconds), newest copy.
    let addedAt: Int?
    /// Release / first-air date, YYYY-MM-DD.
    let released: String?
    /// Shows: seasons. Collections: titles in the collection.
    let childCount: Int?
    /// Shows only: when the newest episode arrived (epoch seconds).
    let lastEpisodeAt: Int?
    /// Shows only: position in Plex's "Last Episode Date Added" order.
    let episodeRank: Int?
    /// Where the title is: "plex", "silo" or both.
    let servers: [String]
}

struct LibraryGridList: Codable, Sendable {
    static let currentSchema = 2
    let schema: Int
    let type: String
    /// The section ids read, so a changed library mapping forces a re-read.
    let sectionIds: [String]
    let cachedAt: Double
    let items: [LibraryGridItem]
}

enum LibraryGridError: Error, CustomStringConvertible {
    case notConfigured
    case noLibraries(String)
    case plex(String)

    var description: String {
        switch self {
        case .notConfigured: return "Plex is not configured (server and token in Settings > Connections)."
        case .noLibraries(let type): return "No Plex library is mapped for \(type) (Settings > Libraries)."
        case .plex(let detail): return "Could not read the Plex library: \(detail)"
        }
    }
}

actor PlexLibraryGrid {
    struct Section: Sendable {
        let id: String
        let isUHD: Bool
    }

    private let cacheDirectory: URL
    private var memory: [String: LibraryGridList] = [:]
    private var inFlight: [String: Task<LibraryGridList, Error>] = [:]

    /// How many of each show library's newest episodes are read for exact
    /// "last episode added" dates (as in PUM).
    private let recentEpisodes = 5000
    /// Plex page size while reading a library.
    private let pageSize = 2000

    init(cacheDirectory: URL) {
        self.cacheDirectory = cacheDirectory
    }

    /// The list for `type` ("tv", "movie" or "collection").
    func list(
        type: String, sections: [Section], server: String, token: String,
        maxAgeHours: Int, refresh: Bool
    ) async throws -> (list: LibraryGridList, fromCache: Bool) {
        guard !server.isEmpty, !token.isEmpty else { throw LibraryGridError.notConfigured }
        guard !sections.isEmpty else { throw LibraryGridError.noLibraries(type) }
        let ids = sections.map(\.id)

        if !refresh {
            let cached = memory[type] ?? readCache(type)
            if let cached, isFresh(cached, sectionIds: ids, maxAgeHours: maxAgeHours) {
                memory[type] = cached
                return (cached, true)
            }
        }

        // Two devices opening the grid at once share one Plex read.
        if let running = inFlight[type] {
            return (try await running.value, false)
        }
        let episodeWindow = recentEpisodes
        let size = pageSize
        let task = Task { [sections] in
            try await Self.read(type: type, sections: sections, server: server, token: token,
                                recentEpisodes: episodeWindow, pageSize: size)
        }
        inFlight[type] = task
        defer { inFlight[type] = nil }

        let list = try await task.value
        memory[type] = list
        writeCache(list)
        return (list, false)
    }

    /// Forget a cached list (e.g. after the library mapping changes).
    func invalidate() {
        memory.removeAll()
    }

    private func isFresh(_ list: LibraryGridList, sectionIds: [String], maxAgeHours: Int) -> Bool {
        guard list.schema == LibraryGridList.currentSchema, list.sectionIds == sectionIds else { return false }
        guard maxAgeHours > 0 else { return false }
        return Date().timeIntervalSince1970 - list.cachedAt < Double(maxAgeHours) * 3600
    }

    // MARK: Cache file

    private func cacheURL(_ type: String) -> URL {
        cacheDirectory.appendingPathComponent("library-cache-\(type).json")
    }

    private func readCache(_ type: String) -> LibraryGridList? {
        guard let data = try? Data(contentsOf: cacheURL(type)) else { return nil }
        return try? JSONDecoder().decode(LibraryGridList.self, from: data)
    }

    private func writeCache(_ list: LibraryGridList) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: cacheURL(list.type), options: .atomic)
    }

    // MARK: Reading Plex

    private struct Row {
        let ratingKey: String
        let guid: String?
        let title: String
        let sortTitle: String
        let year: Int?
        let tmdbId: Int?
        let thumb: String?
        let addedAt: Int?
        let released: String?
        let childCount: Int?
        var lastEpisodeAt: Int?
        var episodeRank: Int?
        let isUHD: Bool
    }

    private static func read(
        type: String, sections: [Section], server: String, token: String,
        recentEpisodes: Int, pageSize: Int
    ) async throws -> LibraryGridList {
        let plexType: Int
        switch type {
        case "tv": plexType = 2
        case "movie": plexType = 1
        default: plexType = 18
        }

        var rows: [Row] = []
        for section in sections {
            var params = "type=\(plexType)&includeGuids=1"
                + "&excludeElements=Media,Genre,Director,Writer,Role,Country,Field,Rating,Image,UltraBlurColors,Producer,Similar,Location,Label,Collection"
            if plexType == 2 { params += "&sort=episode.addedAt:desc" }

            var sectionRows: [Row] = []
            var start = 0
            while true {
                let page = try await fetchMetadata(
                    server: server, token: token,
                    path: "/library/sections/\(section.id)/all", query: params,
                    start: start, size: pageSize
                )
                sectionRows += page.items.compactMap { row(from: $0, isUHD: section.isUHD) }
                start += page.items.count
                if page.items.isEmpty || start >= page.total { break }
            }

            if plexType == 2 {
                let dates = (try? await recentEpisodeDates(
                    server: server, token: token, sectionId: section.id, limit: recentEpisodes
                )) ?? [:]
                applyLastEpisodeDates(&sectionRows, dates: dates)
            }
            rows += sectionRows
        }

        let items = merge(rows, isCollection: plexType == 18)
        return LibraryGridList(
            schema: LibraryGridList.currentSchema, type: type,
            sectionIds: sections.map(\.id), cachedAt: Date().timeIntervalSince1970, items: items
        )
    }

    private static func row(from m: [String: Any], isUHD: Bool) -> Row? {
        guard let key = string(m["ratingKey"]), let title = m["title"] as? String else { return nil }
        var tmdbId: Int?
        for g in m["Guid"] as? [[String: Any]] ?? [] {
            if let id = g["id"] as? String, id.hasPrefix("tmdb://") {
                tmdbId = Int(id.dropFirst("tmdb://".count))
                break
            }
        }
        let guid = m["guid"] as? String
        var usableGuid: String? = guid
        if let g = guid, g.hasPrefix("local://") || g.hasPrefix("com.plexapp.agents.none") || g.hasPrefix("collection://") {
            usableGuid = nil
        }
        return Row(
            ratingKey: key,
            guid: usableGuid,
            title: title,
            sortTitle: ((m["titleSort"] as? String) ?? title).lowercased(),
            year: int(m["year"]),
            tmdbId: tmdbId,
            thumb: m["thumb"] as? String,
            addedAt: int(m["addedAt"]),
            released: m["originallyAvailableAt"] as? String,
            childCount: int(m["childCount"]),
            lastEpisodeAt: nil,
            episodeRank: nil,
            isUHD: isUHD
        )
    }

    /// One entry per title: HD and 4K copies of the same title merge.
    private static func merge(_ rows: [Row], isCollection: Bool) -> [LibraryGridItem] {
        var order: [String] = []
        var groups: [String: [Row]] = [:]
        for r in rows {
            let key: String
            if isCollection {
                key = "c:" + r.title.lowercased()
            } else {
                key = r.guid ?? "rk:\(r.ratingKey)"
            }
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(r)
        }
        return order.compactMap { key -> LibraryGridItem? in
            guard let group = groups[key], let first = group.first else { return nil }
            // The standard-library copy leads (its poster, title and ids).
            let lead = group.first(where: { !$0.isUHD }) ?? first
            let hasHD = group.contains(where: { !$0.isUHD })
            let has4K = group.contains(where: { $0.isUHD })
            var libs: [String] = []
            if hasHD { libs.append("HD") }
            if has4K { libs.append("4K") }
            return LibraryGridItem(
                id: key,
                title: lead.title,
                sortTitle: lead.sortTitle,
                year: lead.year ?? group.compactMap(\.year).first,
                tmdbId: lead.tmdbId ?? group.compactMap(\.tmdbId).first,
                thumb: lead.thumb ?? group.compactMap(\.thumb).first,
                libs: libs,
                ratingKeys: group.map(\.ratingKey),
                addedAt: group.compactMap(\.addedAt).max(),
                released: lead.released ?? group.compactMap(\.released).first,
                childCount: group.compactMap(\.childCount).max(),
                lastEpisodeAt: group.compactMap(\.lastEpisodeAt).max(),
                episodeRank: group.compactMap(\.episodeRank).min(),
                servers: [ScanServer.plex.rawValue]
            )
        }
    }

    /// { show ratingKey: newest episode's addedAt } from the section's
    /// `limit` most recently added episodes, in one light request.
    private static func recentEpisodeDates(
        server: String, token: String, sectionId: String, limit: Int
    ) async throws -> [String: Int] {
        let page = try await fetchMetadata(
            server: server, token: token,
            path: "/library/sections/\(sectionId)/all",
            query: "type=4&sort=addedAt:desc"
                + "&excludeElements=Media,Genre,Director,Writer,Role,Country,Guid,Field,Image,UltraBlurColors,Rating",
            start: 0, size: limit
        )
        var dates: [String: Int] = [:]
        for e in page.items {
            guard let show = string(e["grandparentRatingKey"]), let added = int(e["addedAt"]) else { continue }
            dates[show] = max(dates[show] ?? 0, added)
        }
        return dates
    }

    /// Rows arrive in Plex's last-episode-added order (newest first). Each
    /// gets its rank, and the exact date when its newest episode is among the
    /// recent ones read; otherwise an estimate no later than the show above
    /// it (its own added date when that is earlier).
    private static func applyLastEpisodeDates(_ rows: inout [Row], dates: [String: Int]) {
        var previous: Int?
        for i in rows.indices {
            var value = dates[rows[i].ratingKey] ?? rows[i].addedAt
            if let p = previous, let v = value, v > p { value = p }
            if value == nil, let p = previous { value = p }
            rows[i].episodeRank = i
            rows[i].lastEpisodeAt = value
            if let value { previous = value }
        }
    }

    struct Page {
        let items: [[String: Any]]
        let total: Int
    }

    /// One page of a Plex metadata list. Also used by the full library scan.
    static func fetchMetadata(
        server: String, token: String, path: String, query: String, start: Int, size: Int
    ) async throws -> Page {
        let base = server.hasSuffix("/") ? String(server.dropLast()) : server
        let urlString = "\(base)\(path)?\(query)&X-Plex-Container-Start=\(start)&X-Plex-Container-Size=\(size)&X-Plex-Token=\(token)"
        guard let url = URL(string: urlString) else { throw LibraryGridError.plex("bad URL") }
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.asyncData(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LibraryGridError.plex("HTTP \(http.statusCode) for \(path)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let container = json["MediaContainer"] as? [String: Any] else {
            throw LibraryGridError.plex("unexpected response for \(path)")
        }
        let items = container["Metadata"] as? [[String: Any]] ?? []
        let total = int(container["totalSize"]) ?? (start + items.count)
        return Page(items: items, total: total)
    }

    static func string(_ v: Any?) -> String? {
        if let s = v as? String, !s.isEmpty { return s }
        if let n = v as? Int { return String(n) }
        return nil
    }

    static func int(_ v: Any?) -> Int? {
        if let n = v as? Int { return n }
        if let s = v as? String { return Int(s) }
        return nil
    }
}
