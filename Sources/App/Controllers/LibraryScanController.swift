//
//  LibraryScanController.swift
//  Arya
//
//  Full library scan (see LibraryScanRunner.swift). :server = plex | silo.
//
//  GET  /api/library-scan                    both servers: configured? latest scan
//  GET  /api/library-scan/:server            progress of the latest scan, past scans
//  GET  /api/library-scan/:server/libraries  libraries to choose from
//  GET  /api/library-scan/:server/history    titles scanned; ?library= &status=
//                                            &q= &offset= &limit=
//  POST /api/library-scan/:server/start      { libraryIds, onlyChanged, delaySeconds }
//  POST /api/library-scan/:server/resume     { delaySeconds? }
//  POST /api/library-scan/:server/stop
//

import Vapor

struct LibraryScanStartRequest: Content {
    let libraryIds: [String]
    let onlyChanged: Bool
    let delaySeconds: Double
}

struct LibraryScanResumeRequest: Content {
    let delaySeconds: Double?
}

struct LibraryScanCountsDTO: Content {
    let updated: Int
    let unchanged: Int
    let noArtwork: Int
    let failed: Int
    let images: Int
    let processed: Int

    init(_ c: ScanCounts) {
        updated = c.updated; unchanged = c.unchanged; noArtwork = c.noArtwork
        failed = c.failed; images = c.images; processed = c.processed
    }
}

struct LibraryScanJobDTO: Content {
    struct Library: Content {
        let id: String
        let name: String
        let kind: String
        /// nil until the library's title list has been read.
        let total: Int?
        let counts: LibraryScanCountsDTO
    }
    let id: String
    let state: ScanState
    let active: Bool
    let canResume: Bool
    let startedAt: Int
    let finishedAt: Int?
    let activeSeconds: Int
    let onlyChanged: Bool
    let delaySeconds: Double
    let message: String?
    let warnings: [String]
    /// nil until every library's title list has been read.
    let total: Int?
    let counts: LibraryScanCountsDTO
    let libraries: [Library]

    init(_ j: ScanJob) {
        id = j.id; state = j.state; active = j.state.isActive; canResume = j.canResume
        startedAt = j.startedAt; finishedAt = j.finishedAt; activeSeconds = j.activeSeconds
        onlyChanged = j.onlyChanged; delaySeconds = j.delaySeconds
        message = j.message; warnings = j.warnings
        let totals = j.libraries.compactMap(\.total)
        total = totals.count == j.libraries.count && j.state != .listing ? totals.reduce(0, +) : nil
        counts = LibraryScanCountsDTO(j.counts)
        libraries = j.libraries.map {
            Library(id: $0.library.id, name: $0.library.name, kind: $0.library.kind, total: $0.total,
                    counts: LibraryScanCountsDTO($0.counts))
        }
    }
}

struct LibraryScanServerDTO: Content {
    let server: ScanServer
    let configured: Bool
    let address: String
    let job: LibraryScanJobDTO?
}

struct LibraryScanStatusDTO: Content {
    struct Run: Content {
        let id: String
        let startedAt: Int
        let endedAt: Int
        let state: ScanState
        let libraries: [String]
        let counts: LibraryScanCountsDTO
    }
    let job: LibraryScanJobDTO?
    let stopping: Bool
    let activity: String?
    let current: LibraryScanRunner.Current?
    let recent: [LibraryScanRunner.Recent]
    let runs: [Run]
}

struct LibraryScanLibraryDTO: Content {
    let id: String
    let name: String
    let kind: String
    let lastScannedAt: Int?
    let last: LibraryScanCountsDTO
}

struct LibraryScanHistoryDTO: Content {
    struct Item: Content {
        let library: String
        let title: String
        let status: ScanItemStatus
        let images: Int
        let note: String?
        let at: Int
    }
    let total: Int
    let items: [Item]
}

struct LibraryScanController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        let scan = routes.grouped("library-scan")
        scan.get(use: overview)
        scan.get(":server", use: status)
        scan.get(":server", "libraries", use: libraries)
        scan.get(":server", "history", use: history)
        scan.post(":server", "start", use: start)
        scan.post(":server", "resume", use: resume)
        scan.post(":server", "stop", use: stop)
    }

    // MARK: Reading

    @Sendable
    func overview(req: Request) async throws -> [LibraryScanServerDTO] {
        let state = try req.appStateOrAbort()
        let conn = await state.connection()
        var result: [LibraryScanServerDTO] = []
        for server in ScanServer.allCases {
            let address = Self.address(server, conn)
            let job = try await state.libraryScan(server).status(address: address).job
            result.append(LibraryScanServerDTO(
                server: server, configured: Self.isConfigured(server, conn), address: address,
                job: job.map(LibraryScanJobDTO.init)))
        }
        return result
    }

    @Sendable
    func status(req: Request) async throws -> LibraryScanStatusDTO {
        let (state, server) = try context(req)
        let s = try await state.libraryScan(server).status(address: Self.address(server, await state.connection()))
        return LibraryScanStatusDTO(
            job: s.job.map(LibraryScanJobDTO.init), stopping: s.stopping, activity: s.activity,
            current: s.current, recent: s.recent,
            runs: s.runs.map {
                .init(id: $0.id, startedAt: $0.startedAt, endedAt: $0.endedAt, state: $0.state,
                      libraries: $0.libraries, counts: LibraryScanCountsDTO($0.counts))
            })
    }

    @Sendable
    func libraries(req: Request) async throws -> [LibraryScanLibraryDTO] {
        let (state, server) = try context(req)
        let (target, address, _) = try await target(req, state: state, server: server)
        let list: [ScanLibrary]
        do { list = try await target.libraries() } catch {
            throw Abort(.badGateway, reason:
                "Could not read \(server.displayName)'s libraries: \(target.describe(error, type: nil))")
        }
        var result: [LibraryScanLibraryDTO] = []
        for lib in list {
            let last = try await state.libraryScan(server).librarySummary(address: address, library: lib.id)
            result.append(LibraryScanLibraryDTO(id: lib.id, name: lib.name, kind: lib.kind,
                                                lastScannedAt: last.lastAt, last: LibraryScanCountsDTO(last.counts)))
        }
        return result
    }

    @Sendable
    func history(req: Request) async throws -> LibraryScanHistoryDTO {
        let (state, server) = try context(req)
        let raw = req.query[String.self, at: "status"] ?? ""
        let status = ScanItemStatus(rawValue: raw)
        if !raw.isEmpty, status == nil { throw Abort(.badRequest, reason: "Unknown status '\(raw)'.") }
        let library = req.query[String.self, at: "library"].flatMap { $0.isEmpty ? nil : $0 }
        let page = try await state.libraryScan(server).titles(
            address: Self.address(server, await state.connection()), library: library, status: status,
            search: req.query[String.self, at: "q"] ?? "",
            offset: max(0, req.query[Int.self, at: "offset"] ?? 0),
            limit: min(max(1, req.query[Int.self, at: "limit"] ?? 100), 500))
        return LibraryScanHistoryDTO(total: page.total, items: page.items.map {
            .init(library: $0.lib, title: $0.title, status: $0.status, images: $0.images, note: $0.note, at: $0.at)
        })
    }

    // MARK: Commands

    @Sendable
    func start(req: Request) async throws -> LibraryScanStatusDTO {
        let (state, server) = try context(req)
        let body = try req.content.decode(LibraryScanStartRequest.self)
        let (target, address, warnings) = try await target(req, state: state, server: server)
        do {
            try await state.libraryScan(server).start(
                target: target, address: address, assetRoot: state.config.assetPath,
                libraryIds: body.libraryIds, onlyChanged: body.onlyChanged,
                delaySeconds: body.delaySeconds, imagePause: await state.configStore.preferences().scanImagePause, warnings: warnings)
        } catch let halt as ScanHalt {
            throw Abort(.conflict, reason: halt.message)
        }
        return try await status(req: req)
    }

    @Sendable
    func resume(req: Request) async throws -> LibraryScanStatusDTO {
        let (state, server) = try context(req)
        let body = try req.content.decode(LibraryScanResumeRequest.self)
        let (target, address, warnings) = try await target(req, state: state, server: server)
        do {
            try await state.libraryScan(server).resume(
                target: target, address: address, assetRoot: state.config.assetPath,
                delaySeconds: body.delaySeconds, imagePause: await state.configStore.preferences().scanImagePause, warnings: warnings)
        } catch let halt as ScanHalt {
            throw Abort(.conflict, reason: halt.message)
        }
        return try await status(req: req)
    }

    @Sendable
    func stop(req: Request) async throws -> LibraryScanStatusDTO {
        let (state, server) = try context(req)
        await state.libraryScan(server).stop()
        return try await status(req: req)
    }

    // MARK: Helpers

    private func context(_ req: Request) throws -> (AppState, ScanServer) {
        guard let server = req.parameters.get("server").flatMap(ScanServer.init(rawValue:)) else {
            throw Abort(.notFound, reason: "Unknown server. Use plex or silo.")
        }
        return (try req.appStateOrAbort(), server)
    }

    private static func address(_ server: ScanServer, _ conn: EffectiveConnection) -> String {
        server == .plex ? conn.plexServer : conn.siloServer
    }

    private static func isConfigured(_ server: ScanServer, _ conn: EffectiveConnection) -> Bool {
        server == .plex ? !conn.plexServer.isEmpty && !conn.plexToken.isEmpty : conn.siloAPIKey != nil
    }

    private func target(_ req: Request, state: AppState, server: ScanServer) async throws
        -> (target: any LibraryScanTarget, address: String, warnings: [String]) {
        let conn = await state.connection()
        guard Self.isConfigured(server, conn) else {
            throw Abort(.unprocessableEntity, reason: "\(server.displayName) is not configured (Settings > Connections).")
        }
        // The scan outlives this request, so it logs to the app's logger.
        let logger = req.application.logger
        switch server {
        case .plex:
            return (PlexScanTarget(plex: state.plex, address: conn.plexServer, token: conn.plexToken, logger: logger),
                    conn.plexServer, [])
        case .silo:
            let base = SiloController.callbackBase(req: req, configured: state.config.siloCallbackURL)
            let warnings = base != nil ? [] : [
                "Title cards are left out: Silo cannot reach this app at the address you are using. "
                    + "Set SILO_CALLBACK_URL in .env (e.g. http://192.168.1.10:9292)."
            ]
            return (SiloScanTarget(sender: SiloArtworkSender(
                silo: state.silo, tokens: state.siloFetchTokens, server: conn.siloServer,
                apiKey: conn.siloAPIKey ?? "", callbackBase: base)), conn.siloServer, warnings)
        }
    }
}
