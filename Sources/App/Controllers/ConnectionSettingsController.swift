//
//  ConnectionSettingsController.swift
//  Arya
//
//  Settings > Connections and Settings > Advanced (log level):
//
//  GET  /api/settings/connection        effective values and their source
//  PUT  /api/settings/connection        set or reset overrides (partial)
//  POST /api/settings/test/tmdb         check the effective TMDB key
//  (POST /api/settings/test/silo lives in SiloController.)
//
//  Override model: a value saved here is stored in config.json and wins over
//  the .env value; "reset" removes the override so .env applies again.
//  Changes take effect immediately (per-request lookup via
//  AppState.connection(), plus applyRuntimeOverrides() for the log level
//  and log level). No container restart.
//
//  Secrets (TMDB key, Plex token, Silo key) are never sent to the
//  browser: only their source and last four characters. With LAN access
//  without a password, any device on the LAN can open Settings, so returning
//  the full values would hand them to every guest on the network.
//
//  ASSET_PATH_HOST is reported read-only. It is a Docker bind mount fixed
//  before the app starts; nothing inside the container can change it.
//

import Vapor

// MARK: - DTOs

struct SecretFieldDTO: Content {
    let source: String          // "override" | "env" | "unset"
    let hint: String?           // e.g. "••••3f9a" for the effective value
    let envSet: Bool            // whether .env has a value to fall back to
    let envHint: String?
}

struct PlainFieldDTO: Content {
    let source: String          // "override" | "env" | "unset" | "default"
    let value: String?          // effective value
    let envValue: String?
}

struct ConnectionSettingsDTO: Content {
    let tmdbApiKey: SecretFieldDTO
    let plexServer: PlainFieldDTO
    let plexToken: SecretFieldDTO
    let siloServer: PlainFieldDTO
    let siloApiKey: SecretFieldDTO
    let logLevel: PlainFieldDTO
    let logLevels: [String]
    let assetPath: String       // inside the container, e.g. /assets
    let assetPathHost: String?  // host folder mounted there (read-only)
    let configPath: String
}

/// One field's change: `set` a new value, or `reset` to the .env value.
struct FieldChange: Content {
    let set: String?
    let reset: Bool?
}

struct ConnectionUpdateDTO: Content {
    let tmdbApiKey: FieldChange?
    let plexServer: FieldChange?
    let plexToken: FieldChange?
    let siloServer: FieldChange?
    let siloApiKey: FieldChange?
    let logLevel: FieldChange?
}

struct ConnectionTestDTO: Content {
    let ok: Bool
    let error: String?
}

// MARK: - Controller

struct ConnectionSettingsController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        routes.get("settings", "connection", use: show)
        routes.put("settings", "connection", use: update)
        routes.post("settings", "test", "tmdb", use: testTMDB)
    }

    @Sendable
    func show(req: Request) async throws -> Response {
        let state = try req.appStateOrAbort()
        let dto = await Self.snapshot(state)
        let response = try await dto.encodeResponse(for: req)
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return response
    }

    @Sendable
    func update(req: Request) async throws -> Response {
        let state = try req.appStateOrAbort()
        let body = try req.content.decode(ConnectionUpdateDTO.self)
        var o = await state.configStore.overrides()
        let env = state.config

        o.tmdbAPIKey = try Self.apply(body.tmdbApiKey, to: o.tmdbAPIKey, env: env.tmdbAPIKey,
                                      name: "TMDB API key", required: true, validate: Self.validateSecret)
        o.plexServer = try Self.apply(body.plexServer, to: o.plexServer, env: env.plexServer,
                                      name: "Plex server", required: false, validate: Self.validatePlexServer)
        o.plexToken = try Self.apply(body.plexToken, to: o.plexToken, env: env.plexToken,
                                     name: "Plex token", required: false, validate: Self.validateSecret)
        o.siloServer = try Self.apply(body.siloServer, to: o.siloServer, env: env.siloServer,
                                      name: "Silo server", required: false, validate: Self.validateSiloServer)
        o.siloAPIKey = try Self.apply(body.siloApiKey, to: o.siloAPIKey, env: env.siloAPIKey,
                                      name: "Silo API key", required: false, validate: Self.validateSecret)
        o.logLevel = try Self.apply(body.logLevel, to: o.logLevel, env: env.logLevel,
                                    name: "Log level", required: false, validate: Self.validateLogLevel)

        // Only checked when a server changes, so an unrelated save still works.
        if [body.plexServer, body.plexToken, body.siloServer, body.siloApiKey].contains(where: { $0 != nil }) {
            let next = state.effectiveConnection(o)
            guard next.plexConfigured || next.siloConfigured else {
                throw Abort(.badRequest, reason:
                    "Arya needs at least one media server: keep an address and key for Plex or for Silo.")
            }
        }

        try await state.configStore.updateOverrides(o)
        await state.applyRuntimeOverrides()
        req.logger.notice("Connection settings updated in Settings.")

        return try await Self.snapshot(state).encodeResponse(for: req)
    }

    @Sendable
    func testTMDB(req: Request) async throws -> ConnectionTestDTO {
        let state = try req.appStateOrAbort()
        let key = await state.connection().tmdbAPIKey
        guard !key.isEmpty else { return ConnectionTestDTO(ok: false, error: "No TMDB API key is set.") }
        do {
            try await state.tmdb.validateKey(key)
            return ConnectionTestDTO(ok: true, error: nil)
        } catch {
            return ConnectionTestDTO(ok: false, error: "\(error)")
        }
    }

    // MARK: - Helpers

    /// Applies one field change to the current override. nil change = keep.
    private static func apply(
        _ change: FieldChange?, to current: String?, env: String?,
        name: String, required: Bool, validate: (String, String) throws -> String
    ) throws -> String? {
        guard let change else { return current }
        if change.reset == true {
            if required && ConnectionOverrides.pick(nil, env: env) == nil {
                throw Abort(.badRequest, reason: "\(name) has no .env value to fall back to; set a value instead.")
            }
            return nil
        }
        guard let raw = change.set else { return current }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            // Clearing an optional value (a server, log level) here means
            // "use .env"; a required one cannot be blanked.
            if required { throw Abort(.badRequest, reason: "\(name) cannot be empty.") }
            return nil
        }
        return try validate(trimmed, name)
    }

    private static func validateSecret(_ value: String, _ name: String) throws -> String {
        guard value.count <= 512, !value.contains(where: { $0.isWhitespace }) else {
            throw Abort(.badRequest, reason: "\(name) looks malformed (no spaces, at most 512 characters).")
        }
        return value
    }

    private static func validatePlexServer(_ value: String, _ name: String) throws -> String {
        try validateServerURL(value, name, example: "http://192.168.1.10:32400")
    }

    private static func validateSiloServer(_ value: String, _ name: String) throws -> String {
        try validateServerURL(value, name, example: "http://192.168.1.20:8090")
    }

    private static func validateServerURL(_ value: String, _ name: String, example: String) throws -> String {
        var v = value
        while v.hasSuffix("/") { v.removeLast() }
        guard let url = URL(string: v), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty else {
            throw Abort(.badRequest, reason: "\(name) must be a URL like \(example).")
        }
        return v
    }

    private static func validateLogLevel(_ value: String, _ name: String) throws -> String {
        guard let level = LogLevelControl.parse(value) else {
            throw Abort(.badRequest, reason:
                "Log level must be one of: \(LogLevelControl.names.joined(separator: ", ")).")
        }
        return level.rawValue
    }

    /// "••••3f9a": enough to recognise a value without revealing it.
    private static func hint(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value.count >= 12 ? "••••" + String(value.suffix(4)) : "••••"
    }

    private static func source(_ override: String?, env: String?) -> String {
        if let o = override, !o.trimmingCharacters(in: .whitespaces).isEmpty { return "override" }
        if let e = env, !e.isEmpty { return "env" }
        return "unset"
    }

    private static func secret(_ override: String?, env: String?) -> SecretFieldDTO {
        SecretFieldDTO(
            source: source(override, env: env),
            hint: hint(ConnectionOverrides.pick(override, env: env)),
            envSet: env != nil,
            envHint: hint(env)
        )
    }

    static func snapshot(_ state: AppState) async -> ConnectionSettingsDTO {
        let o = await state.configStore.overrides()
        let env = state.config
        let levelSource = source(o.logLevel, env: env.logLevel)
        return ConnectionSettingsDTO(
            tmdbApiKey: secret(o.tmdbAPIKey, env: env.tmdbAPIKey),
            plexServer: PlainFieldDTO(
                source: source(o.plexServer, env: env.plexServer),
                value: ConnectionOverrides.pick(o.plexServer, env: env.plexServer),
                envValue: env.plexServer
            ),
            plexToken: secret(o.plexToken, env: env.plexToken),
            siloServer: PlainFieldDTO(
                source: source(o.siloServer, env: env.siloServer),
                value: ConnectionOverrides.pick(o.siloServer, env: env.siloServer),
                envValue: env.siloServer
            ),
            siloApiKey: secret(o.siloAPIKey, env: env.siloAPIKey),
            logLevel: PlainFieldDTO(
                source: levelSource == "unset" ? "default" : levelSource,
                value: LogLevelControl.shared.level.rawValue,
                envValue: env.logLevel
            ),
            logLevels: LogLevelControl.names,
            assetPath: env.assetPath,
            assetPathHost: env.assetPathHost,
            configPath: env.configPath
        )
    }
}
