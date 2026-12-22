//
//  entrypoint.swift
//  Arya
//
//  Async program entry point. Boots the Vapor application, runs configure(),
//  and serves until shutdown.
//

import Vapor
import Logging

@main
enum Entrypoint {
    static func main() async throws {
        var env = try Environment.detect()
        // Same console output as Vapor's default bootstrap, but the level is
        // changeable at runtime (see RuntimeLogLevel.swift). LOG_LEVEL sets
        // the initial level; a Settings override is applied in configure().
        try LoggingSystem.bootstrap(from: &env) { level in
            LogLevelControl.shared.set(level)
            let console = Terminal()
            return { (label: String) in
                DynamicLevelLogHandler(base: ConsoleLogger(label: label, console: console, level: level))
            }
        }

        let app = try await Application.make(env)

        do {
            try await configure(app)
        } catch {
            app.logger.report(error: error)
            try? await app.asyncShutdown()
            throw error
        }

        try await app.execute()
        try await app.asyncShutdown()
    }
}
