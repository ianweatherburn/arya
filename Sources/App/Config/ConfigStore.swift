//
//  ConfigStore.swift
//  Arya
//
//  The writable application configuration, persisted as config.json on a
//  dedicated volume. Holds everything EXCEPT the secrets in
//  AppConfig / .env; values the user overrides in Settings are kept here.
//
//  Contents:
//    - preferences : showTMDBID, plexShowAssetPreview, gridSize
//    - cache       : history max, image cache size, thumbnail multiplier
//    - plexLibraries : the four logical slots (shows, shows4K, movies,
//                      movies4K), each mapping to { sectionId, name,
//                      assetFolder }
//    - searchHistory : recent searches
//
//  Implemented as an actor so concurrent requests can read/update safely.
//  Single-user, so last-write-wins to the file is sufficient.
//

import Foundation

// MARK: - Persisted Shapes

struct Preferences: Codable, Sendable {
    var showTMDBID: Bool
    /// "Show artwork previews before updating media servers": thumbnails in
    /// the Update Plex / Silo / Servers dialog. The key keeps its first name
    /// so existing config.json files still load.
    var plexShowAssetPreview: Bool
    var gridSize: String
    /// "Always overwrite existing images when saving": when a TMDB or Mediux
    /// save would collide with an existing file of the same asset name,
    /// replace it without asking. Off means the user is asked.
    var overwriteExistingDownloads: Bool
    /// "Always update 4K library": pre-ticks "Also update the 4K library" in
    /// the Update Plex dialog. The user can still untick it per update.
    var alwaysUpdate4K: Bool
    /// "Show local assets for the first search result": opens the Show
    /// Local panel on the top result row of each search.
    var showFirstResultLocalAssets: Bool
    /// "Enable Mediux": shows the Mediux buttons and allows Mediux calls.
    /// Mediux's public API needs no account or token, so it is on by default.
    var mediuxEnabled: Bool
    /// Mediux language codes in order of preference ("xx" = textless). Sets
    /// in these languages are listed first, in this order.
    var mediuxLanguages: [String]

    static let defaultMediuxLanguages = ["xx", "en"]

    /// "Enable TMDB artwork": shows TMDB's posters, backdrops and logos.
    /// Off only hides TMDB as an artwork source; search, titles and folder
    /// names still come from TMDB.
    var tmdbEnabled: Bool
    /// "Enable ThePosterDB": shows the ThePosterDB buttons.
    var tpdbEnabled: Bool
    /// "Read ThePosterDB's website": find and save posters by reading
    /// theposterdb.com's pages (it has no API). Off on a new install, because
    /// it goes against ThePosterDB's terms; an existing config.json without
    /// this key keeps the behaviour it had (on).
    var tpdbScrapeEnabled: Bool
    /// "Import ThePosterDB ZIP files": save posters from a set ZIP the user
    /// downloaded from ThePosterDB while signed in.
    var tpdbZipEnabled: Bool

    /// At least one artwork source must stay on; ThePosterDB counts only
    /// when one of its two ways in is on.
    var hasArtworkSource: Bool {
        tmdbEnabled || mediuxEnabled || (tpdbEnabled && (tpdbScrapeEnabled || tpdbZipEnabled))
    }

    /// Poster grid (search box empty): default order per type, as
    /// "<field>-<asc|desc>" with field title | released | added | episode
    /// (episode = Plex's "Last Episode Date Added", shows only).
    var gridSortTV: String
    var gridSortMovie: String
    var gridSortCollection: String
    /// "Refresh interval": minutes after which the poster grid's lists are read
    /// from Plex and Silo again by themselves (0 = only when asked). Replaced
    /// `libraryCacheHours`, which an older config.json may still hold.
    var gridRefreshMinutes: Int
    /// Plex Unavailable Manager's address (e.g. http://192.168.1.10:33400).
    /// When set, movie and show results get a "Check files" link to it.
    var pumURL: String
    /// Full library scan: seconds to wait after each title (the scan dialog
    /// starts with this value) and between two images of one title.
    var scanTitlePause: Double
    var scanImagePause: Double
    /// "Combine Update Plex and Update Silo": one "Update Servers" button
    /// that scans and updates both. Off keeps the two buttons.
    var combineServerUpdates: Bool
    /// On a phone a title shows one artwork source at a time; this one first.
    var phoneSource: String

    static let defaultGridRefreshMinutes = 120
    static let phoneSources: Set<String> = ["tmdb", "mediux", "tpdb"]
    static let defaultPhoneSource = "tmdb"
    /// At most 30 days.
    static let gridRefreshMinutesRange = 0...43_200

    static let defaultScanTitlePause = 1.0
    static let defaultScanImagePause = 0.3
    static let scanTitlePauseRange = 0.5...60.0
    static let scanImagePauseRange = 0.1...10.0

    static let gridSorts: Set<String> = [
        "title-asc", "title-desc", "released-desc", "released-asc",
        "added-desc", "added-asc", "episode-desc", "episode-asc"
    ]

    init(
        showTMDBID: Bool, plexShowAssetPreview: Bool, gridSize: String,
        overwriteExistingDownloads: Bool = false, alwaysUpdate4K: Bool = false,
        showFirstResultLocalAssets: Bool = true,
        mediuxEnabled: Bool = true,
        mediuxLanguages: [String] = Preferences.defaultMediuxLanguages,
        tmdbEnabled: Bool = true,
        tpdbEnabled: Bool = true,
        tpdbScrapeEnabled: Bool = false,
        tpdbZipEnabled: Bool = true,
        gridSortTV: String = "episode-desc",
        gridSortMovie: String = "added-desc",
        gridSortCollection: String = "added-desc",
        gridRefreshMinutes: Int = Preferences.defaultGridRefreshMinutes,
        pumURL: String = "",
        scanTitlePause: Double = Preferences.defaultScanTitlePause,
        scanImagePause: Double = Preferences.defaultScanImagePause,
        combineServerUpdates: Bool = false,
        phoneSource: String = Preferences.defaultPhoneSource
    ) {
        self.showTMDBID = showTMDBID
        self.plexShowAssetPreview = plexShowAssetPreview
        self.gridSize = gridSize
        self.overwriteExistingDownloads = overwriteExistingDownloads
        self.alwaysUpdate4K = alwaysUpdate4K
        self.showFirstResultLocalAssets = showFirstResultLocalAssets
        self.mediuxEnabled = mediuxEnabled
        self.mediuxLanguages = mediuxLanguages
        self.tmdbEnabled = tmdbEnabled
        self.tpdbEnabled = tpdbEnabled
        self.tpdbScrapeEnabled = tpdbScrapeEnabled
        self.tpdbZipEnabled = tpdbZipEnabled
        self.gridSortTV = gridSortTV
        self.gridSortMovie = gridSortMovie
        self.gridSortCollection = gridSortCollection
        self.gridRefreshMinutes = gridRefreshMinutes
        self.pumURL = pumURL
        self.scanTitlePause = scanTitlePause
        self.scanImagePause = scanImagePause
        self.combineServerUpdates = combineServerUpdates
        self.phoneSource = phoneSource
    }

    /// Fields added after the first release are decoded leniently. Without
    /// this, an existing config.json lacking a new key would fail to decode
    /// and ConfigStore would fall back to defaults, wiping library mappings
    /// and history.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.showTMDBID = try c.decode(Bool.self, forKey: .showTMDBID)
        self.plexShowAssetPreview = try c.decode(Bool.self, forKey: .plexShowAssetPreview)
        self.gridSize = try c.decode(String.self, forKey: .gridSize)
        self.overwriteExistingDownloads =
            try c.decodeIfPresent(Bool.self, forKey: .overwriteExistingDownloads) ?? false
        self.alwaysUpdate4K =
            try c.decodeIfPresent(Bool.self, forKey: .alwaysUpdate4K) ?? false
        self.showFirstResultLocalAssets =
            try c.decodeIfPresent(Bool.self, forKey: .showFirstResultLocalAssets) ?? true
        self.mediuxEnabled =
            try c.decodeIfPresent(Bool.self, forKey: .mediuxEnabled) ?? true
        self.mediuxLanguages =
            try c.decodeIfPresent([String].self, forKey: .mediuxLanguages) ?? Preferences.defaultMediuxLanguages
        self.tmdbEnabled = try c.decodeIfPresent(Bool.self, forKey: .tmdbEnabled) ?? true
        self.tpdbEnabled = try c.decodeIfPresent(Bool.self, forKey: .tpdbEnabled) ?? true
        self.tpdbScrapeEnabled = try c.decodeIfPresent(Bool.self, forKey: .tpdbScrapeEnabled) ?? true
        self.tpdbZipEnabled = try c.decodeIfPresent(Bool.self, forKey: .tpdbZipEnabled) ?? true
        self.gridSortTV = try c.decodeIfPresent(String.self, forKey: .gridSortTV) ?? "episode-desc"
        self.gridSortMovie = try c.decodeIfPresent(String.self, forKey: .gridSortMovie) ?? "added-desc"
        self.gridSortCollection = try c.decodeIfPresent(String.self, forKey: .gridSortCollection) ?? "added-desc"
        self.gridRefreshMinutes =
            try c.decodeIfPresent(Int.self, forKey: .gridRefreshMinutes) ?? Preferences.defaultGridRefreshMinutes
        self.pumURL = try c.decodeIfPresent(String.self, forKey: .pumURL) ?? ""
        self.scanTitlePause =
            try c.decodeIfPresent(Double.self, forKey: .scanTitlePause) ?? Preferences.defaultScanTitlePause
        self.scanImagePause =
            try c.decodeIfPresent(Double.self, forKey: .scanImagePause) ?? Preferences.defaultScanImagePause
        self.combineServerUpdates = try c.decodeIfPresent(Bool.self, forKey: .combineServerUpdates) ?? false
        self.phoneSource = try c.decodeIfPresent(String.self, forKey: .phoneSource) ?? Preferences.defaultPhoneSource
    }

    static let defaults = Preferences(
        showTMDBID: false,
        plexShowAssetPreview: true,
        gridSize: "medium",
        overwriteExistingDownloads: false,
        alwaysUpdate4K: false,
        showFirstResultLocalAssets: true
    )
}

struct CacheSettings: Codable, Sendable {
    var maxHistoryItems: Int
    var maxCachedItems: Int
    var cacheMultiplier: Int

    static let defaults = CacheSettings(
        maxHistoryItems: 20,
        maxCachedItems: 100,
        cacheMultiplier: 4
    )
}

/// One logical Plex library slot. `sectionId` is the numeric Plex section key
/// used by the API; `name` is the human-readable library title (cosmetic);
/// `assetFolder` is the sub-path under ASSET_PATH where this library's asset
/// folders live (e.g. "shows" or "movies").
struct PlexLibraryMapping: Codable, Sendable {
    var sectionId: String
    var name: String
    var assetFolder: String

    static let empty = PlexLibraryMapping(sectionId: "", name: "", assetFolder: "")
}

struct PlexLibraryMappings: Codable, Sendable {
    var shows: PlexLibraryMapping
    var shows4K: PlexLibraryMapping
    var movies: PlexLibraryMapping
    var movies4K: PlexLibraryMapping

    static let defaults = PlexLibraryMappings(
        shows: .empty,
        shows4K: .empty,
        movies: .empty,
        movies4K: .empty
    )
}

struct SearchHistoryItem: Codable, Identifiable, Sendable, Equatable {
    var id: UUID
    var searchText: String
    var mediaType: MediaType
    var timestamp: Date

    init(searchText: String, mediaType: MediaType) {
        self.id = UUID()
        self.searchText = searchText
        self.mediaType = mediaType
        self.timestamp = Date()
    }
}

/// The full on-disk document.
/// Values set in Settings that take precedence over the .env file. nil (or
/// empty) means "use .env". Secrets stored here sit in config.json on the
/// config volume, alongside the .env they override; keep both private.
struct ConnectionOverrides: Codable, Sendable, Equatable {
    var tmdbAPIKey: String?
    var plexServer: String?
    var plexToken: String?
    var siloServer: String?
    var siloAPIKey: String?
    var logLevel: String?

    static let empty = ConnectionOverrides()

    /// The override if it is set and non-blank, else the .env value.
    static func pick(_ override: String?, env: String?) -> String? {
        if let o = override?.trimmingCharacters(in: .whitespacesAndNewlines), !o.isEmpty { return o }
        if let e = env?.trimmingCharacters(in: .whitespacesAndNewlines), !e.isEmpty { return e }
        return nil
    }
}

struct AppConfigFile: Codable, Sendable {
    var preferences: Preferences
    var cache: CacheSettings
    var plexLibraries: PlexLibraryMappings
    var searchHistory: [SearchHistoryItem]
    var overrides: ConnectionOverrides = .empty

    static let defaults = AppConfigFile(
        preferences: .defaults,
        cache: .defaults,
        plexLibraries: .defaults,
        searchHistory: []
    )
}

extension AppConfigFile {
    /// `overrides` was added later: decode it leniently so an older
    /// config.json still loads (a failed decode would reset the whole file
    /// to defaults, losing library mappings and history).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.preferences = try c.decode(Preferences.self, forKey: .preferences)
        self.cache = try c.decode(CacheSettings.self, forKey: .cache)
        self.plexLibraries = try c.decode(PlexLibraryMappings.self, forKey: .plexLibraries)
        self.searchHistory = try c.decode([SearchHistoryItem].self, forKey: .searchHistory)
        self.overrides = (try? c.decodeIfPresent(ConnectionOverrides.self, forKey: .overrides)) ?? .empty
    }
}

// MARK: - Config Store

actor ConfigStore {
    private let fileURL: URL
    private(set) var document: AppConfigFile

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// Loads config.json from `path`. If the file does not exist (first run),
    /// a default document is created and written so subsequent edits persist.
    init(path: String) throws {
        self.fileURL = URL(fileURLWithPath: path)

        let fm = FileManager.default

        // Ensure the parent directory exists.
        let parent = fileURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: parent.path) {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        }

        if fm.fileExists(atPath: fileURL.path) {
            let data = try Data(contentsOf: fileURL)
            // Tolerate older/partial files by falling back to defaults on decode failure.
            let localDecoder = JSONDecoder()
            localDecoder.dateDecodingStrategy = .iso8601
            if let loaded = try? localDecoder.decode(AppConfigFile.self, from: data) {
                self.document = loaded
            } else {
                self.document = .defaults
            }
        } else {
            self.document = .defaults
            // Best-effort initial write; if it fails, surface the error at boot.
            let data = try encoder.encode(self.document)
            try data.write(to: fileURL, options: [.atomic])
        }
    }

    // MARK: Persistence

    private func persist() throws {
        let data = try encoder.encode(document)
        try data.write(to: fileURL, options: [.atomic])
    }

    // MARK: Read accessors

    func snapshot() -> AppConfigFile { document }
    func preferences() -> Preferences { document.preferences }
    func cacheSettings() -> CacheSettings { document.cache }
    func plexLibraries() -> PlexLibraryMappings { document.plexLibraries }
    func overrides() -> ConnectionOverrides { document.overrides }
    func searchHistory() -> [SearchHistoryItem] { document.searchHistory }

    /// Returns the mapping for a (type, uhd) slot.
    func mapping(for type: MediaType, uhd: Bool) -> PlexLibraryMapping {
        switch (type, uhd) {
        case (.tv, false):
            return document.plexLibraries.shows
        case (.tv, true):
            return document.plexLibraries.shows4K
        case (.movie, false), (.collection, false):
            return document.plexLibraries.movies
        case (.movie, true), (.collection, true):
            return document.plexLibraries.movies4K
        }
    }

    // MARK: Mutations

    func updatePreferences(_ newValue: Preferences) throws {
        document.preferences = newValue
        try persist()
    }

    func updateCacheSettings(_ newValue: CacheSettings) throws {
        document.cache = newValue
        try persist()
    }

    func updatePlexLibraries(_ newValue: PlexLibraryMappings) throws {
        document.plexLibraries = newValue
        try persist()
    }

    func updateOverrides(_ newValue: ConnectionOverrides) throws {
        document.overrides = newValue
        try persist()
    }

    /// Adds a search to history, de-duplicating by text+type and trimming to
    /// the configured maximum.
    func addToSearchHistory(searchText: String, mediaType: MediaType) throws {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        document.searchHistory.removeAll {
            $0.searchText.lowercased() == trimmed.lowercased() && $0.mediaType == mediaType
        }
        document.searchHistory.insert(
            SearchHistoryItem(searchText: trimmed, mediaType: mediaType),
            at: 0
        )

        let maxItems = document.cache.maxHistoryItems
        if document.searchHistory.count > maxItems {
            document.searchHistory = Array(document.searchHistory.prefix(maxItems))
        }
        try persist()
    }

    func clearSearchHistory() throws {
        document.searchHistory.removeAll()
        try persist()
    }

    func removeFromHistory(id: UUID) throws {
        document.searchHistory.removeAll { $0.id == id }
        try persist()
    }
}
