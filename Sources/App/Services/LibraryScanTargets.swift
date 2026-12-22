//
//  LibraryScanTargets.swift
//  Arya
//
//  What the full library scan needs from a server, for Plex and for Silo.
//  Images are sent with the same code as Update Plex and Update Silo.
//

import Foundation
import Logging
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum ScanFailure: Sendable {
    /// Only this image or title: note it and go on.
    case item
    /// The server asks for less (429 / 503): wait, then try again.
    case busy
    /// No answer: wait, check that the server is up, then try again.
    case unreachable
    /// The key or token was refused: nothing else will work either.
    case refused
}

protocol LibraryScanTarget: Sendable {
    var server: ScanServer { get }
    func libraries() async throws -> [ScanLibrary]
    /// One page of a library's titles; nil when there are no more.
    func items(in library: ScanLibrary, page: String?) async throws -> (items: [ScanItem], next: String?)
    func accepts(_ slot: ScanSlot) -> Bool
    /// Matches season posters and title cards to the server's seasons and
    /// episodes. Images without a match are left out of the result.
    func tasks(for item: ScanItem, images: [ScanImage]) async throws -> [ScanTask]
    func send(_ task: ScanTask, library: ScanLibrary) async throws
    func classify(_ error: Error) -> ScanFailure
    func describe(_ error: Error, type: AssetType?) -> String
}

extension LibraryScanTarget {
    static func networkFailure(_ error: URLError) -> ScanFailure {
        switch error.code {
        case .userAuthenticationRequired: return .refused
        case .badURL, .fileDoesNotExist: return .item
        // Includes a dropped connection, which arrives as .badServerResponse.
        // If the server turns out to be up, only this image or title fails.
        default: return .unreachable
        }
    }

    static func text(_ error: URLError) -> String {
        switch error.code {
        case .timedOut: return "No answer in time."
        case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet, .dnsLookupFailed:
            return "Could not connect."
        case .userAuthenticationRequired: return "The access token was refused."
        case .fileDoesNotExist: return "The image file could not be read."
        default: return error.localizedDescription
        }
    }

    /// Everything that is not a season poster or title card goes to the title itself.
    static func ownTasks(_ item: ScanItem, _ images: [ScanImage]) -> [ScanTask] {
        images.compactMap { image in
            switch image.slot {
            case .seasonPoster, .titleCard: return nil
            default: return ScanTask(image: image, type: image.slot.assetType(for: item.type), targetId: item.id)
            }
        }
    }

    static func seasons(of images: [ScanImage]) -> (posters: Set<Int>, cards: Set<Int>) {
        var posters = Set<Int>(), cards = Set<Int>()
        for image in images {
            if case .seasonPoster(let s) = image.slot { posters.insert(s) }
            if case .titleCard(let s, _) = image.slot { cards.insert(s) }
        }
        return (posters, cards)
    }
}

// MARK: - Plex

struct PlexScanTarget: LibraryScanTarget {
    let plex: PlexService
    let address: String
    let token: String
    let logger: Logger
    var server: ScanServer { .plex }

    private var updater: PlexUpdateService { PlexUpdateService(plex: plex, assetRoot: "", logger: logger) }
    private static let pageSize = 500

    /// Every movie and TV library. Music and photo libraries have no artwork here.
    func libraries() async throws -> [ScanLibrary] {
        try await plex.fetchLibraries(server: address, token: token)
            .filter { $0.type == "movie" || $0.type == "show" }
            .map { ScanLibrary(id: $0.key, name: $0.title, kind: $0.type) }
    }

    /// Titles first, then the library's collections. Page tokens are
    /// "<plex type>:<offset>".
    func items(in library: ScanLibrary, page: String?) async throws -> (items: [ScanItem], next: String?) {
        let titleType = library.kind == "show" ? 2 : 1
        let parts = (page ?? "\(titleType):0").split(separator: ":").compactMap { Int($0) }
        let (type, start) = (parts[0], parts[1])
        let result = try await PlexLibraryGrid.fetchMetadata(
            server: address, token: token, path: "/library/sections/\(library.id)/all",
            query: "type=\(type)&includeGuids=1&sort=titleSort"
                + "&excludeElements=Media,Genre,Director,Writer,Role,Country,Field,Rating,Image,UltraBlurColors,Producer,Similar,Location,Label,Collection",
            start: start, size: Self.pageSize
        )
        let media: MediaType = type == 2 ? .tv : type == 1 ? .movie : .collection
        let items = result.items.compactMap { m -> ScanItem? in
            guard let key = PlexLibraryGrid.string(m["ratingKey"]), let title = m["title"] as? String else { return nil }
            let tmdb = (m["Guid"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
                .first { $0.hasPrefix("tmdb://") }
            return ScanItem(id: key, title: title, year: media == .collection ? nil : PlexLibraryGrid.int(m["year"]),
                            tmdbId: tmdb.flatMap { Int($0.dropFirst("tmdb://".count)) }, type: media)
        }
        let end = start + result.items.count
        if !result.items.isEmpty, end < result.total { return (items, "\(type):\(end)") }
        return (items, type == 18 ? nil : "18:0")
    }

    func accepts(_ slot: ScanSlot) -> Bool { true }

    func tasks(for item: ScanItem, images: [ScanImage]) async throws -> [ScanTask] {
        var tasks = Self.ownTasks(item, images)
        let wanted = Self.seasons(of: images)
        guard !wanted.posters.isEmpty || !wanted.cards.isEmpty else { return tasks }

        let seasons = try await plex.getSeasons(server: address, token: token, showRatingKey: item.id)
        let keys = Dictionary(seasons.map { ($0.index, $0.ratingKey) }, uniquingKeysWith: { a, _ in a })
        var episodes: [Int: [Int: String]] = [:]
        for s in wanted.cards.sorted() {
            guard let key = keys[s] else { continue }
            let list = try await plex.getEpisodes(server: address, token: token, seasonRatingKey: key)
            episodes[s] = Dictionary(list.map { ($0.index, $0.ratingKey) }, uniquingKeysWith: { a, _ in a })
        }
        for image in images {
            switch image.slot {
            case .seasonPoster(let s):
                if let key = keys[s] { tasks.append(ScanTask(image: image, type: .seasonPoster, targetId: key)) }
            case .titleCard(let s, let e):
                if let key = episodes[s]?[e] {
                    tasks.append(ScanTask(image: image, type: .episodeTitleCard, targetId: key))
                }
            default: break
            }
        }
        return tasks
    }

    /// As in Update Plex, a show or movie loses its "Overlay" label before
    /// its poster is replaced, so Kometa knows to draw the overlay again.
    func send(_ task: ScanTask, library: ScanLibrary) async throws {
        if task.type == .moviePoster || task.type == .showPoster {
            do {
                _ = try await plex.removeOverlayLabelIfPresent(
                    server: address, token: token, sectionId: library.id, ratingKey: task.targetId)
            } catch {
                logger.warning("Library scan: could not remove the Overlay label of \(task.targetId): \(error.localizedDescription)")
            }
        }
        try await updater.send(server: address, token: token, task: PlexUpdateService.CandidateTask(
            taskId: "", type: task.type, displayName: task.image.slot.label,
            filePath: task.image.path, ratingKey: task.targetId, sectionId: library.id))
    }

    func classify(_ error: Error) -> ScanFailure {
        if let e = error as? PlexHTTPError { return e.status == 429 || e.status == 503 ? .busy : .item }
        if let e = error as? URLError { return Self.networkFailure(e) }
        return .item
    }

    func describe(_ error: Error, type: AssetType?) -> String {
        if let e = error as? URLError { return Self.text(e) }
        if let e = error as? LibraryGridError { return e.description }
        if error is DecodingError { return "Plex sent an unexpected answer. Check the Plex token, and that Plex is not restarting." }
        return error.localizedDescription
    }
}

// MARK: - Silo

actor SiloScanTarget: LibraryScanTarget {
    nonisolated let sender: SiloArtworkSender
    nonisolated var server: ScanServer { .silo }
    private var profileId: String?

    init(sender: SiloArtworkSender) {
        self.sender = sender
    }

    func libraries() async throws -> [ScanLibrary] {
        try await sender.silo.libraries(server: sender.server, apiKey: sender.apiKey)
            .map { ScanLibrary(id: $0.id, name: $0.name, kind: $0.type ?? "") }
    }

    /// Movies first, then series: a library may hold both. Page tokens are
    /// "<kind>|<cursor>".
    func items(in library: ScanLibrary, page: String?) async throws -> (items: [ScanItem], next: String?) {
        let parts = (page ?? "movie|").split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let (kind, cursor) = (parts[0], parts[1])
        let result = try await sender.silo.libraryPage(
            server: sender.server, apiKey: sender.apiKey, libraryId: library.id, kind: kind,
            cursor: cursor.isEmpty ? nil : cursor)
        let items = result.items.map {
            ScanItem(id: $0.contentId, title: $0.title ?? $0.contentId, year: $0.year,
                     tmdbId: $0.tmdbId.flatMap { Int($0) }, type: kind == "movie" ? .movie : .tv)
        }
        if let next = result.next { return (items, "\(kind)|\(next)") }
        return (items, kind == "movie" ? "series|" : nil)
    }

    /// Silo has no square-art slot, and can only take title cards when it can
    /// reach this app.
    nonisolated func accepts(_ slot: ScanSlot) -> Bool {
        switch slot {
        case .squareArt: return false
        case .titleCard: return sender.callbackBase != nil
        default: return true
        }
    }

    func tasks(for item: ScanItem, images: [ScanImage]) async throws -> [ScanTask] {
        var tasks = Self.ownTasks(item, images)
        let wanted = Self.seasons(of: images)
        guard !wanted.posters.isEmpty || !wanted.cards.isEmpty else { return tasks }

        let silo = sender.silo, server = sender.server, key = sender.apiKey
        let profile: String
        if let profileId { profile = profileId } else {
            profile = try await silo.primaryProfileId(server: server, apiKey: key)
            profileId = profile
        }
        let list = try await silo.seasons(server: server, apiKey: key, profileId: profile, seriesId: item.id)
        let seasons = Dictionary(list.map { ($0.seasonNumber, $0.contentId) }, uniquingKeysWith: { a, _ in a })
        var episodes: [Int: [Int: String]] = [:]
        for s in wanted.cards.sorted() where seasons[s] != nil {
            let found = try await silo.episodes(server: server, apiKey: key, profileId: profile,
                                                seriesId: item.id, season: s)
            episodes[s] = Dictionary(found.map { ($0.episodeNumber, $0.contentId) }, uniquingKeysWith: { a, _ in a })
        }
        for image in images {
            switch image.slot {
            case .seasonPoster(let s):
                if let id = seasons[s] { tasks.append(ScanTask(image: image, type: .seasonPoster, targetId: id)) }
            case .titleCard(let s, let e):
                if let id = episodes[s]?[e] {
                    tasks.append(ScanTask(image: image, type: .episodeTitleCard, targetId: id))
                }
            default: break
            }
        }
        return tasks
    }

    func send(_ task: ScanTask, library: ScanLibrary) async throws {
        try await sender.send(type: task.type, contentId: task.targetId, path: task.image.path)
    }

    nonisolated func classify(_ error: Error) -> ScanFailure {
        switch error as? SiloService.SiloError {
        case .http(429, _), .http(503, _): return .busy
        case .http(401, _), .http(403, _), .notConfigured, .badServerURL: return .refused
        case .unreachable: return .unreachable
        default: return .item
        }
    }

    nonisolated func describe(_ error: Error, type: AssetType?) -> String {
        if let e = error as? SiloService.SiloError {
            return type.map { sender.message(for: e, type: $0) } ?? e.description
        }
        if let e = error as? SiloArtworkSender.SendError { return e.description }
        return error.localizedDescription
    }
}
