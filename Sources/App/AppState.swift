//
//  AppState.swift
//  Arya
//
//  Holds the long-lived application services and configuration, constructed
//  once at boot and shared across requests. Stored on the Vapor Application
//  via a StorageKey so controllers can reach it through
//  `req.application.appState()`.
//

import Vapor

final class AppState: Sendable {
    let config: AppConfig
    let configStore: ConfigStore
    let tmdb: TMDBService
    let plex: PlexService
    let fileStore: FileStore
    let imageProcessor: ImageProcessor
    let mediux: MediuxService
    /// ThePosterDB (website reading) and its ZIP imports.
    let tpdb: TPDbService
    let tpdbZips = TPDbZipStore()
    let silo: SiloService
    /// Title cards Silo may fetch while an Update Silo call is in flight.
    let siloFetchTokens = SiloFetchTokens()
    /// Slows down password guessing on the login page.
    let loginLimiter = LoginLimiter()

    /// Downscaled previews of on-disk artwork for the Show Local panel. Keys
    /// include the file's size and mtime, so a replaced file never serves a
    /// stale preview. ~400 entries is roughly 10-25 MB.
    let localThumbCache = LRUCache<String, LocalThumbnail>(capacity: 400)

    /// Title lists for the poster grid shown while the search box is empty,
    /// one per server, cached next to config.json.
    let libraryGrid: PlexLibraryGrid
    let siloGrid: SiloLibraryGrid

    /// Full library scans, one runner per server.
    private let libraryScans: [ScanServer: LibraryScanRunner]
    func libraryScan(_ server: ScanServer) -> LibraryScanRunner { libraryScans[server]! }

    init(
        config: AppConfig,
        configStore: ConfigStore,
        tmdb: TMDBService,
        plex: PlexService,
        fileStore: FileStore,
        imageProcessor: ImageProcessor,
        mediux: MediuxService,
        tpdb: TPDbService,
        silo: SiloService,
        logger: Logger
    ) {
        self.config = config
        self.configStore = configStore
        self.tmdb = tmdb
        self.plex = plex
        self.fileStore = fileStore
        self.imageProcessor = imageProcessor
        self.mediux = mediux
        self.tpdb = tpdb
        self.silo = silo
        let configDirectory = URL(fileURLWithPath: config.configPath).deletingLastPathComponent()
        self.libraryGrid = PlexLibraryGrid(cacheDirectory: configDirectory)
        self.siloGrid = SiloLibraryGrid(silo: silo, cacheDirectory: configDirectory)
        self.libraryScans = Dictionary(uniqueKeysWithValues: ScanServer.allCases.map {
            ($0, LibraryScanRunner(server: $0, configDirectory: configDirectory, logger: logger))
        })
    }
}

/// The effective connection settings: a Settings override if one is saved,
/// otherwise the .env value. Read per request so a change applies at once.
struct EffectiveConnection: Sendable {
    let tmdbAPIKey: String
    let plexServer: String
    let plexToken: String
    /// Silo endpoint ("" when unset; there is no default address).
    let siloServer: String
    /// nil = Silo integration off. Also nil while no Silo server is set, so
    /// a key is never sent to an address the user did not choose.
    let siloAPIKey: String?

    /// A server counts as set up only with both its address and its key.
    var plexConfigured: Bool { !plexServer.isEmpty && !plexToken.isEmpty }
    var siloConfigured: Bool { siloAPIKey != nil }

    /// For routes that only make sense with Plex.
    func requirePlex() throws {
        guard plexConfigured else {
            throw Abort(.unprocessableEntity, reason:
                "Plex is not configured (server and token in Settings > Connections).")
        }
    }
}

extension AppState {
    func connection() async -> EffectiveConnection {
        effectiveConnection(await configStore.overrides())
    }

    /// The connection that a set of overrides would give.
    func effectiveConnection(_ o: ConnectionOverrides) -> EffectiveConnection {
        let siloServer = ConnectionOverrides.pick(o.siloServer, env: config.siloServer)
        return EffectiveConnection(
            tmdbAPIKey: ConnectionOverrides.pick(o.tmdbAPIKey, env: config.tmdbAPIKey) ?? "",
            plexServer: ConnectionOverrides.pick(o.plexServer, env: config.plexServer) ?? "",
            plexToken: ConnectionOverrides.pick(o.plexToken, env: config.plexToken) ?? "",
            siloServer: siloServer ?? "",
            siloAPIKey: siloServer == nil
                ? nil : ConnectionOverrides.pick(o.siloAPIKey, env: config.siloAPIKey)
        )
    }

    /// Applies the "Enable Mediux" and ThePosterDB settings and the
    /// effective log level to the running services. Called at boot and
    /// after Settings changes.
    func applyRuntimeOverrides() async {
        let o = await configStore.overrides()
        let prefs = await configStore.preferences()
        mediux.setEnabled(prefs.mediuxEnabled)
        tpdb.setFlags(enabled: prefs.tpdbEnabled, scrape: prefs.tpdbScrapeEnabled, zip: prefs.tpdbZipEnabled)
        let level = LogLevelControl.parse(ConnectionOverrides.pick(o.logLevel, env: config.logLevel)) ?? .info
        LogLevelControl.shared.set(level)
    }
}

struct LocalThumbnail: Sendable {
    let data: Data
    let contentType: String
}

// MARK: - Application storage wiring

extension Application {
    private struct AppStateKey: StorageKey {
        typealias Value = AppState
    }

    var appState: AppState? {
        get { storage[AppStateKey.self] }
        set { storage[AppStateKey.self] = newValue }
    }

    /// Convenience accessor that throws if the state was not configured, so a
    /// programming error surfaces clearly rather than as a nil crash.
    ///
    /// Named `requireAppState()` rather than `appState()` because a method
    /// sharing the exact name of the `appState` stored property above is an
    /// invalid redeclaration in Swift.
    func requireAppState() throws -> AppState {
        guard let state = appState else {
            throw Abort(.internalServerError, reason: "AppState not configured.")
        }
        return state
    }
}

extension Request {
    func appStateOrAbort() throws -> AppState {
        try application.requireAppState()
    }
}
