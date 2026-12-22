//
//  AppConfig.swift
//  Arya
//
//  Loads the immutable, secret, and container-level configuration from
//  environment variables. These are supplied via the .env file referenced
//  by docker-compose.yml and are NEVER written back by the application.
//
//  TMDB_API_KEY, PLEX_SERVER, PLEX_TOKEN and LOG_LEVEL can
//  be overridden in Settings (stored in config.json); the values here are
//  the .env baseline. Use AppState.connection() for the effective values.
//  The "required" check for them happens in configure(), after overrides
//  are known, so a value set only in Settings also satisfies it.
//
//  Secrets live here (and only here):
//    - TMDB_API_KEY   : TMDB v3 API key
//    - PLEX_TOKEN     : X-Plex-Token (optional with Silo)
//    - PLEX_SERVER    : Plex endpoint, e.g. http://192.168.1.10:32400
//                       (optional with Silo)
//    - APP_PASSWORD   : single shared password for the login screen
//
//  Container-level settings:
//    - ASSET_PATH     : the read-write directory (bind mount) where TMDB
//                       images are saved AND where Plex asset folders live.
//    - CONFIG_PATH    : path to the writable config.json (defaults under ASSET
//                       config volume). Holds preferences, history, mappings.
//    - PORT           : HTTP listen port (default 8080)
//
//  Mediux (see MediuxService.swift) needs no configuration here: its public
//  API takes no token. It is switched on and off in Settings.
//
//  Silo (see SiloService.swift). At least one of Plex and Silo must be set up:
//    - SILO_API_KEY             : Silo API key of an admin account (unset = off)
//    - SILO_SERVER              : Silo endpoint, e.g. http://192.168.1.20:8090 (unset = off)
//    - SILO_CALLBACK_URL        : how Silo reaches this app to fetch title cards
//                                 (default: the address the browser used)
//
//  Optional LAN access without a password (see TrustedNetworks.swift):
//    - TRUSTED_NETWORKS         : e.g. 192.168.1.0/24 (unset = feature off)
//    - TRUSTED_NETWORKS_EXCLUDE : addresses that must still log in
//    - TRUSTED_HOSTNAMES        : names (besides IP literals) the browser may use
//

import Vapor

struct AppConfig: Sendable {
    /// .env baselines (nil when unset). Overridable in Settings.
    let tmdbAPIKey: String?
    let plexToken: String?
    let plexServer: String?
    let logLevel: String?
    /// Host folder bind-mounted at ASSET_PATH, for display only. The app
    /// cannot change it: Docker sets the mount before the app starts.
    let assetPathHost: String?
    let appPassword: String
    let assetPath: String
    let configPath: String
    let port: Int
    /// Silo baselines (nil when unset). Server and key are overridable in
    /// Settings; Silo features stay hidden while no key is set.
    let siloServer: String?
    let siloAPIKey: String?
    let siloCallbackURL: String?
    /// nil when TRUSTED_NETWORKS is unset (password required for everyone).
    let trustedNetworks: TrustedNetworkPolicy?

    /// Reads configuration from the process environment. Throws a clear,
    /// human-readable error if any required secret is missing, so a
    /// misconfigured container fails fast at boot with an actionable message
    /// rather than failing mysteriously on the first request.
    static func load() throws -> AppConfig {
        func required(_ key: String) throws -> String {
            guard let value = Environment.get(key), !value.isEmpty else {
                throw ConfigError.missingRequiredValue(key)
            }
            return value
        }
        func optional(_ key: String) -> String? {
            guard let value = Environment.get(key)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return nil }
            return value
        }

        let assetPath = try required("ASSET_PATH")

        // config.json lives on its own writable volume by default, but the
        // location is overridable. Defaults to /config/config.json.
        let configPath = Environment.get("CONFIG_PATH") ?? "/config/config.json"

        let port = Environment.get("PORT").flatMap(Int.init) ?? 8080

        return AppConfig(
            tmdbAPIKey: optional("TMDB_API_KEY"),
            plexToken: optional("PLEX_TOKEN"),
            plexServer: optional("PLEX_SERVER"),
            logLevel: optional("LOG_LEVEL"),
            assetPathHost: optional("ASSET_PATH_HOST"),
            appPassword: try required("APP_PASSWORD"),
            assetPath: assetPath,
            configPath: configPath,
            port: port,
            siloServer: optional("SILO_SERVER"),
            siloAPIKey: optional("SILO_API_KEY"),
            siloCallbackURL: optional("SILO_CALLBACK_URL"),
            trustedNetworks: try TrustedNetworkPolicy.load()
        )
    }
}

enum ConfigError: Error, CustomStringConvertible {
    case missingRequiredValue(String)
    case noMediaServer

    var description: String {
        switch self {
        case .missingRequiredValue(let key):
            return """
            Required environment variable '\(key)' is missing or empty. \
            Set it in your .env file (see .env.example) and recreate the container. \
            (A value saved earlier in Settings > Connections also counts.)
            """
        case .noMediaServer:
            return """
            No media server is set up. Set PLEX_SERVER and PLEX_TOKEN, or SILO_SERVER and \
            SILO_API_KEY, or all four, in your .env file (see .env.example) and recreate the \
            container. (Values saved earlier in Settings > Connections also count.)
            """
        }
    }
}
