//
//  configure.swift
//  Arya
//
//  Boot-time configuration: load secrets from the environment, open the
//  writable config store, construct services, serve the SPA, bind the
//  listen address/port, and register routes.
//

import Vapor

public func configure(_ app: Application) async throws {
    // 1. Load required secrets and container settings from the environment.
    let config = try AppConfig.load()

    // 2. Open the writable config.json (created with defaults on first run).
    let configStore = try ConfigStore(path: config.configPath)

    // 2b. TMDB key and Plex server/token are required, from .env or from a
    //     Settings override saved in config.json.
    let overrides = await configStore.overrides()
    let requiredConnection: [(String, String?, String?)] = [
        ("TMDB_API_KEY", overrides.tmdbAPIKey, config.tmdbAPIKey),
        ("PLEX_SERVER", overrides.plexServer, config.plexServer),
        ("PLEX_TOKEN", overrides.plexToken, config.plexToken),
    ]
    for (key, override, env) in requiredConnection where ConnectionOverrides.pick(override, env: env) == nil {
        throw ConfigError.missingRequiredValue(key)
    }

    // 3. Verify the asset path is writable now, so a bad mount fails fast.
    let fileStore = FileStore(rootPath: config.assetPath)
    try fileStore.verifyWritable()

    // 4. Construct services, sizing caches from persisted settings.
    let cacheSettings = await configStore.cacheSettings()
    let tmdb = TMDBService(
        cacheCapacity: cacheSettings.maxCachedItems,
        thumbnailMultiplier: cacheSettings.cacheMultiplier
    )
    let plex = PlexService(logger: app.logger)
    let imageProcessor = ImageProcessor()
    let mediux = MediuxService(
        enabled: await configStore.preferences().mediuxEnabled,
        cacheCapacity: cacheSettings.maxCachedItems
    )

    let prefs = await configStore.preferences()
    let tpdb = TPDbService(
        enabled: prefs.tpdbEnabled,
        scrape: prefs.tpdbScrapeEnabled,
        zip: prefs.tpdbZipEnabled,
        linkFile: URL(fileURLWithPath: config.configPath)
            .deletingLastPathComponent().appendingPathComponent("tpdb-links.json")
    )

    let silo = SiloService(logger: app.logger)

    // 5. Share everything via AppState on the application.
    app.appState = AppState(
        config: config,
        configStore: configStore,
        tmdb: tmdb,
        plex: plex,
        fileStore: fileStore,
        imageProcessor: imageProcessor,
        mediux: mediux,
        tpdb: tpdb,
        silo: silo,
        logger: app.logger
    )

    // Apply Settings overrides that affect running services (Enable Mediux,
    // log level) before anything else logs or calls out.
    await app.appState?.applyRuntimeOverrides()

    // 6. Authentication is a stateless signed cookie (see Auth.swift), so no
    //    server-side session store or session middleware is needed. The cookie
    //    survives container restarts because its signing key is derived from
    //    APP_PASSWORD, which is stable.

    // Serve the built Svelte SPA's static assets (JS/CSS/etc.) from Public/.
    // No defaultFile here: requests to "/" are handled by the auth-protected
    // HomeController so unauthenticated users are redirected to /login before
    // the app shell is served. The hashed asset bundles carry no secrets and
    // every /api route is independently gated, so serving them is safe.
    let publicDir = app.directory.publicDirectory
    if FileManager.default.fileExists(atPath: publicDir) {
        app.middleware.use(FileMiddleware(publicDirectory: publicDir))
    } else {
        app.logger.warning("Public directory not found at \(publicDir); SPA assets will not be served.")
    }

    // 7. Bind to all interfaces on the configured port so it is reachable from
    //    other machines on the LAN (e.g. a phone or laptop).
    app.http.server.configuration.hostname = "0.0.0.0"
    app.http.server.configuration.port = config.port

    // 8. Allow reasonably large uploads (poster/backdrop image bodies).
    app.routes.defaultMaxBodySize = "25mb"

    // 9. Register routes.
    try routes(app)

    app.logger.info("Arya configured. Listening on port \(config.port). Asset path: \(config.assetPath)")
    app.logger.info(mediux.isEnabled
        ? "Mediux integration enabled (public API, no token needed)."
        : "Mediux integration off (Settings > Enable Mediux).")
    app.logger.info(!prefs.tmdbEnabled
        ? "TMDB artwork hidden (Settings > Enable TMDB artwork); TMDB is still used for search."
        : "TMDB artwork enabled.")
    if tpdb.isEnabled {
        let ways = [tpdb.scrapingAllowed ? "website" : nil, tpdb.zipAllowed ? "ZIP import" : nil].compactMap { $0 }
        app.logger.info("ThePosterDB integration enabled (\(ways.joined(separator: " + "))).")
    } else {
        app.logger.info("ThePosterDB integration off (Settings > Enable ThePosterDB).")
    }
    if let conn = await app.appState?.connection() {
        app.logger.info(conn.siloAPIKey != nil
            ? "Silo integration enabled (\(conn.siloServer))."
            : "Silo integration off (needs SILO_SERVER and SILO_API_KEY, in .env or Settings).")
    }
    app.logger.info("Log level: \(LogLevelControl.shared.level.rawValue).")
    if let policy = config.trustedNetworks {
        app.logger.notice("\(policy.summary)")
    } else {
        app.logger.info("LAN access without password is off (TRUSTED_NETWORKS not set); login required for all clients.")
    }
}
