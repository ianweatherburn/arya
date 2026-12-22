//
//  RuntimeLogLevel.swift
//  Arya
//
//  Lets the log level change while the app runs (Settings > Advanced),
//  without a container restart.
//
//  Vapor normally bootstraps one ConsoleLogger per label with the level from
//  LOG_LEVEL fixed at boot. Instead we bootstrap a thin wrapper around that
//  same ConsoleLogger whose logLevel is read from a shared, lock-protected
//  value. swift-log asks the handler for its level before every log call, and
//  every request creates its logger through this factory, so a change applies
//  to all logging from that moment on. Output format is unchanged.
//

import Vapor
import Logging

/// Process-wide current log level.
final class LogLevelControl: @unchecked Sendable {
    static let shared = LogLevelControl()

    private let lock = NSLock()
    private var current: Logger.Level = .info

    var level: Logger.Level {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    func set(_ level: Logger.Level) {
        lock.lock(); current = level; lock.unlock()
    }

    /// Valid LOG_LEVEL names, lowest to highest.
    static let names: [String] = Logger.Level.allCases.map(\.rawValue)

    static func parse(_ raw: String?) -> Logger.Level? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else { return nil }
        return Logger.Level(rawValue: raw)
    }
}

/// Wraps Vapor's ConsoleLogger; its level always reflects LogLevelControl.
struct DynamicLevelLogHandler: LogHandler {
    private var base: ConsoleLogger

    init(base: ConsoleLogger) {
        self.base = base
        // The wrapper does the filtering; let the base print everything.
        self.base.logLevel = .trace
    }

    var logLevel: Logger.Level {
        get { LogLevelControl.shared.level }
        set { /* set globally via LogLevelControl, not per logger */ }
    }

    var metadata: Logger.Metadata {
        get { base.metadata }
        set { base.metadata = newValue }
    }

    var metadataProvider: Logger.MetadataProvider? {
        get { base.metadataProvider }
        set { base.metadataProvider = newValue }
    }

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { base[metadataKey: key] }
        set { base[metadataKey: key] = newValue }
    }

    func log(event: LogEvent) {
        base.log(event: event)
    }
}
