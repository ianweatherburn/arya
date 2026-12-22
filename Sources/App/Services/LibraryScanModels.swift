//
//  LibraryScanModels.swift
//  Arya
//
//  Types for the full library scan: go through every title in the chosen
//  Plex or Silo libraries and send the artwork saved on disk for it.
//
//    LibraryScanRunner   the job itself (one per server), pacing, stop/resume
//    LibraryScanHistory  what was sent, on disk, per server / library / title
//    LibraryScanTargets  the Plex and Silo specifics
//

import Foundation

enum ScanServer: String, Codable, Sendable, CaseIterable {
    case plex, silo
    var displayName: String { self == .plex ? "Plex" : "Silo" }
}

// MARK: - What is scanned

struct ScanLibrary: Codable, Sendable {
    let id: String
    let name: String
    /// "movie", "show" or whatever the server calls it. Display only.
    let kind: String
}

struct ScanItem: Sendable {
    /// Plex ratingKey or Silo content ID.
    let id: String
    let title: String
    let year: Int?
    let tmdbId: Int?
    let type: MediaType

    var displayTitle: String {
        guard let year, !title.hasSuffix("(\(year))") else { return title }
        return "\(title) (\(year))"
    }
}

/// An artwork slot of a title.
enum ScanSlot: Hashable, Sendable {
    case poster, backdrop, logo, squareArt
    case seasonPoster(Int)
    case titleCard(season: Int, episode: Int)

    /// Stable key used in the history file.
    var key: String {
        switch self {
        case .poster: return "poster"
        case .backdrop: return "backdrop"
        case .logo: return "logo"
        case .squareArt: return "squareArt"
        case .seasonPoster(let s): return "season-\(s)"
        case .titleCard(let s, let e): return "card-\(s)x\(e)"
        }
    }

    var label: String {
        switch self {
        case .poster: return "Poster"
        case .backdrop: return "Backdrop"
        case .logo: return "Logo"
        case .squareArt: return "Square art"
        case .seasonPoster(let s): return s == 0 ? "Specials poster" : "Season \(s) poster"
        case .titleCard(let s, let e): return String(format: "S%02dE%02d", s, e)
        }
    }

    func assetType(for media: MediaType) -> AssetType {
        switch self {
        case .poster: return media == .tv ? .showPoster : media == .movie ? .moviePoster : .collectionPoster
        case .backdrop: return media == .tv ? .showBackdrop : media == .movie ? .movieBackdrop : .collectionBackdrop
        case .logo: return .logo
        case .squareArt: return .squareArt
        case .seasonPoster: return .seasonPoster
        case .titleCard: return .episodeTitleCard
        }
    }
}

/// An image on disk that fills a slot.
struct ScanImage: Sendable {
    let slot: ScanSlot
    let path: String
    /// Name, size and modification time: changes when the file does.
    let fingerprint: String
}

/// An image matched to the server item that receives it.
struct ScanTask: Sendable {
    let image: ScanImage
    let type: AssetType
    /// The title's own id, or its season's or episode's.
    let targetId: String
}

// MARK: - Artwork on disk

/// Finds asset folders by the {tmdb-ID} in their name, so a title that Plex
/// or Silo spells differently from TMDB is still matched. Rebuilt for each
/// library, so folders added during a long scan are picked up.
struct AssetFolderIndex: Sendable {
    private let assetRoot: String
    private var byId: [String: [Int: [String]]] = [:]      // library folder -> tmdb id -> paths
    private var byName: [String: [String: [String]]] = [:] // library folder -> "title (year)" -> paths

    init(assetRoot: String) {
        self.assetRoot = assetRoot
        for lib in [Constants.Media.Types.movies, Constants.Media.Types.shows] {
            let base = "\(assetRoot)/\(lib)"
            for name in (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? [] {
                guard let open = name.range(of: "{tmdb-", options: .backwards),
                      let close = name.range(of: "}", range: open.upperBound..<name.endIndex),
                      let id = Int(name[open.upperBound..<close.lowerBound]) else { continue }
                byId[lib, default: [:]][id, default: []].append("\(base)/\(name)")
                byName[lib, default: [:]][Self.key(String(name[..<open.lowerBound])), default: []]
                    .append("\(base)/\(name)")
            }
        }
    }

    private static func key(_ s: String) -> String {
        s.toFileSystemSafe.lowercased().trimmingCharacters(in: .whitespaces)
    }

    func folder(for item: ScanItem) -> String? {
        if item.type == .collection { return collectionFolder(named: item.title) }
        let lib = item.type == .tv ? Constants.Media.Types.shows : Constants.Media.Types.movies
        let name = Self.key(item.displayTitle)
        if let id = item.tmdbId {
            let hits = byId[lib]?[id] ?? []
            if hits.count < 2 { return hits.first }
            // Two folders with one id (a renamed title): the one named like
            // the item, else the one changed last.
            let wanted = byName[lib]?[name] ?? []
            return hits.first(where: { wanted.contains($0) })
                ?? hits.max(by: { Self.modified($0) < Self.modified($1) })
        }
        // The server has no TMDB id: only an unambiguous exact name counts.
        guard item.year != nil, let hits = byName[lib]?[name], hits.count == 1 else { return nil }
        return hits[0]
    }

    /// Kometa names a collection's folder after the collection alone. The
    /// name is tried with and without " Collection", as Update Plex does.
    private func collectionFolder(named title: String) -> String? {
        let suffix = " Collection"
        let names = [title, title.hasSuffix(suffix) ? String(title.dropLast(suffix.count)) : title + suffix]
        for name in names where !name.isEmpty && name != "." && name != ".." {
            let item = ResolvedItem(tmdbId: 0, title: name, year: "", isCollection: true)
            guard let path = AssetFolderResolver.resolveCollection(
                assetRoot: assetRoot, item: item, preferredLibrary: Constants.Media.Types.movies) else { continue }
            // A collection called "Movies" must not match the movies folder.
            let relative = AssetFolderResolver.relative(path, to: assetRoot)
            if AssetFolderResolver.collectionLibraryPaths.contains(relative) { continue }
            return path
        }
        return nil
    }

    private static func modified(_ path: String) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date) ?? .distantPast
    }

    /// The images Update Plex / Update Silo would pick from a folder.
    static func images(in folder: String, type: MediaType) -> [ScanImage] {
        let scanner = AssetScanner(metadataPath: folder)
        let assets = scanner.scanAssets()
        var found: [(ScanSlot, String)] = []
        if let p = scanner.findPoster(in: assets) { found.append((.poster, p)) }
        if let p = scanner.findBackdrop(in: assets) { found.append((.backdrop, p)) }
        if let p = scanner.findLogo(in: assets) { found.append((.logo, p)) }
        if let p = scanner.findSquareArt(in: assets) { found.append((.squareArt, p)) }
        if type == .tv {
            for s in scanner.findSeasonPosters(in: assets) { found.append((.seasonPoster(s.seasonNumber), s.filePath)) }
            for c in scanner.findEpisodeTitleCards(in: assets) {
                found.append((.titleCard(season: c.season, episode: c.episode), c.filePath))
            }
        }
        return found.compactMap { slot, path in
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
            let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
            let modified = Int((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
            return ScanImage(slot: slot, path: path,
                             fingerprint: "\((path as NSString).lastPathComponent)|\(size)|\(modified)")
        }
    }
}

// MARK: - Job

enum ScanState: String, Codable, Sendable {
    case listing      // reading the libraries' title lists
    case running
    case stopped      // the user stopped it
    case paused       // the scan stopped itself (server down, key refused, ...)
    case interrupted  // the app restarted while it ran
    case finished

    var isActive: Bool { self == .listing || self == .running }
}

struct ScanCounts: Codable, Sendable {
    var updated = 0
    var unchanged = 0
    var noArtwork = 0
    var failed = 0
    var images = 0
    var processed: Int { updated + unchanged + noArtwork + failed }

    mutating func add(_ status: ScanItemStatus, images n: Int) {
        switch status {
        case .updated: updated += 1
        case .unchanged: unchanged += 1
        case .noArtwork: noArtwork += 1
        case .failed: failed += 1
        }
        images += n
    }

    static func + (a: ScanCounts, b: ScanCounts) -> ScanCounts {
        ScanCounts(updated: a.updated + b.updated, unchanged: a.unchanged + b.unchanged,
                   noArtwork: a.noArtwork + b.noArtwork, failed: a.failed + b.failed, images: a.images + b.images)
    }
}

enum ScanItemStatus: String, Codable, Sendable {
    case updated     // at least one image sent, none failed
    case unchanged   // everything on disk was already sent (or has no match)
    case noArtwork   // no asset folder, or nothing usable in it
    case failed      // at least one image failed; retried on resume
}

struct ScanJob: Codable, Sendable {
    let id: String
    let startedAt: Int
    var finishedAt: Int?
    var state: ScanState
    /// Leave out images already sent and unchanged on disk since.
    let onlyChanged: Bool
    /// Pause after each title that needed the server.
    var delaySeconds: Double
    /// Pause between two images of a title. nil in scans from v1.71.
    var imagePause: Double?
    var libraries: [Library]
    /// Why the scan paused itself.
    var message: String?
    var warnings: [String] = []
    /// Time spent running, over all resumes.
    var activeSeconds: Int = 0

    struct Library: Codable, Sendable {
        let library: ScanLibrary
        var total: Int?
        var counts = ScanCounts()
    }
}

/// Stops the whole scan (it stays resumable) with a message for the user.
struct ScanHalt: Error, Sendable {
    let message: String
}
