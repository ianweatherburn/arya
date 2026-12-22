//
//  LibraryScanRunner.swift
//  Arya
//
//  Runs a full library scan for one server. The scan belongs to the app, not
//  to a browser: closing the dialog or the browser does not stop it.
//
//  Being gentle with the server:
//    - one request at a time, never in parallel;
//    - a pause after every title that needed the server and a short one
//      (both in Settings > General) between the images of a title, so a show with hundreds
//      of title cards does not arrive as a burst;
//    - titles without artwork, or with nothing new, make no requests at all;
//    - 429 / 503 and lost connections wait 5, 15, then 45 seconds; if the
//      server still does not answer the scan pauses itself, to be resumed.
//
//  Stopping lets the image being sent finish. Resuming reads the title lists
//  again and leaves out what this scan already did, so titles added in the
//  meantime are included and failed ones are tried once more.
//

import Foundation
import Logging

actor LibraryScanRunner {
    let server: ScanServer
    private let root: URL
    private let logger: Logger

    private var history: LibraryScanHistory?
    private var job: ScanJob?
    private var task: Task<Void, Never>?
    private var stopping = false
    private var runningSince: Date?

    // Live progress
    private var current: Current?
    private var activity: String?
    private var recent: [Recent] = []

    struct Current: Codable, Sendable {
        let libraryId: String
        let title: String
        var step: String
        /// Images of this title sent or tried so far, and how many there are.
        var done: Int
        var total: Int
    }

    struct Recent: Codable, Sendable {
        let library: String
        let title: String
        let status: ScanItemStatus
        let images: Int
        let note: String?
    }

    private static let backoff: [Double] = [5, 15, 45]
    private static let pagePause = 0.25

    init(server: ScanServer, configDirectory: URL, logger: Logger) {
        self.server = server
        self.root = configDirectory.appendingPathComponent("library-scan")
        self.logger = logger
    }

    // MARK: - History file

    /// The history for this server address. Another address is another
    /// server, with its own history. A running scan keeps the one it has.
    private func open(_ address: String) throws -> LibraryScanHistory {
        if let history, task != nil || history.address == address { return history }
        let opened = try LibraryScanHistory(root: root, server: server, address: address)
        history = opened
        job = opened.job
        recent = []
        if var j = job, j.state.isActive {
            // The app stopped while this ran. Count what the history has.
            j.state = .interrupted
            for i in j.libraries.indices {
                j.libraries[i].counts = Self.counts(of: j.id, in: opened, library: j.libraries[i].library.id)
            }
            job = j
            try opened.save(job: j)
        }
        return opened
    }

    private static func counts(of job: String, in history: LibraryScanHistory, library: String) -> ScanCounts {
        var c = ScanCounts()
        for r in history.items[library]?.values.filter({ $0.job == job }) ?? [] { c.add(r.status, images: r.images) }
        return c
    }

    // MARK: - Commands

    func start(target: any LibraryScanTarget, address: String, assetRoot: String,
               libraryIds: [String], onlyChanged: Bool, delaySeconds: Double, imagePause: Double, warnings: [String]) async throws {
        try refuseIfRunning()
        let all: [ScanLibrary]
        do { all = try await target.libraries() } catch {
            throw ScanHalt(message: "Could not read \(server.displayName)'s libraries: \(target.describe(error, type: nil))")
        }
        try refuseIfRunning() // another device may have started one meanwhile
        let chosen = all.filter { libraryIds.contains($0.id) }
        guard !chosen.isEmpty else { throw ScanHalt(message: "Choose at least one library.") }

        let history = try open(address)
        try history.compact()
        let job = ScanJob(
            id: UUID().uuidString, startedAt: Self.now(), state: .listing, onlyChanged: onlyChanged,
            delaySeconds: delaySeconds.clamped(to: Preferences.scanTitlePauseRange), imagePause: imagePause,
            libraries: chosen.map { ScanJob.Library(library: $0) }, warnings: warnings)
        recent = []
        try launch(job, target: target, history: history, assetRoot: assetRoot)
    }

    func resume(target: any LibraryScanTarget, address: String, assetRoot: String,
                delaySeconds: Double?, imagePause: Double, warnings: [String]) throws {
        try refuseIfRunning()
        let history = try open(address)
        guard var job, job.canResume else { throw ScanHalt(message: "There is no scan to resume.") }
        try history.compact()
        job.state = .listing
        job.finishedAt = nil
        job.message = nil
        job.warnings = warnings
        job.imagePause = imagePause
        if let delaySeconds { job.delaySeconds = delaySeconds.clamped(to: Preferences.scanTitlePauseRange) }
        try launch(job, target: target, history: history, assetRoot: assetRoot)
    }

    /// Takes effect once the image being sent is done.
    func stop() {
        guard let task, !stopping else { return }
        stopping = true
        activity = "Stopping after the current image"
        task.cancel()
    }

    private func refuseIfRunning() throws {
        if task != nil { throw ScanHalt(message: "A \(server.displayName) library scan is already running.") }
    }

    private func launch(_ job: ScanJob, target: any LibraryScanTarget, history: LibraryScanHistory, assetRoot: String) throws {
        try history.save(job: job)
        self.job = job
        stopping = false
        runningSince = Date()
        logger.notice("\(server.displayName) library scan started: \(job.libraries.map(\.library.name).joined(separator: ", ")).")
        task = Task { await self.run(target: target, history: history, assetRoot: assetRoot) }
    }

    // MARK: - The scan

    private func run(target: any LibraryScanTarget, history: LibraryScanHistory, assetRoot: String) async {
        var state = ScanState.finished
        var message: String?
        do {
            try await scan(target: target, history: history, assetRoot: assetRoot)
        } catch is CancellationError {
            state = .stopped
        } catch let halt as ScanHalt {
            state = .paused
            message = halt.message
        } catch {
            state = .paused
            message = target.describe(error, type: nil)
        }

        job?.state = state
        job?.message = message
        job?.finishedAt = Self.now()
        job?.activeSeconds += Int(Date().timeIntervalSince(runningSince ?? Date()))
        runningSince = nil
        current = nil
        activity = nil
        stopping = false
        task = nil

        guard let job else { return }
        let c = job.counts
        logger.notice("\(server.displayName) library scan \(state.rawValue): \(c.updated) updated, \(c.unchanged) unchanged, \(c.noArtwork) without artwork, \(c.failed) failed, \(c.images) image(s) sent.\(message.map { " " + $0 } ?? "")")
        do {
            try history.save(job: job)
            try history.save(run: ScanRunSummary(
                id: job.id, startedAt: job.startedAt, endedAt: job.finishedAt ?? Self.now(), state: state,
                libraries: job.libraries.map(\.library.name), counts: c))
        } catch {
            logger.error("Could not save the library scan's state: \(error.localizedDescription)")
        }
    }

    private func scan(target: any LibraryScanTarget, history: LibraryScanHistory, assetRoot: String) async throws {
        guard let job else { return }

        // 1. Title lists, so there are totals to show progress against.
        var lists: [[ScanItem]] = []
        for (i, entry) in job.libraries.enumerated() {
            activity = "Reading \(entry.library.name)"
            var items: [ScanItem] = []
            var page: String?
            repeat {
                let from = page
                do {
                    let result = try await attempt(target) { try await target.items(in: entry.library, page: from) }
                    items += result.items
                    page = result.next
                } catch let error where !(error is CancellationError) && !(error is ScanHalt) {
                    throw ScanHalt(message: "Could not read the library '\(entry.library.name)': \(target.describe(error, type: nil))")
                }
                self.job?.libraries[i].total = items.count
                try await sleep(Self.pagePause)
            } while page != nil

            // Count what this scan already did before it was stopped.
            var counts = ScanCounts()
            items = items.filter { item in
                guard let r = history.items[entry.library.id]?[item.id], r.job == job.id, r.status != .failed else { return true }
                counts.add(r.status, images: r.images)
                return false
            }
            self.job?.libraries[i].counts = counts
            lists.append(items)
        }

        self.job?.state = .running
        activity = nil
        if let j = self.job { try history.save(job: j) }

        // 2. Title by title.
        var failuresInARow = 0
        for (i, entry) in job.libraries.enumerated() {
            let folders = AssetFolderIndex(assetRoot: assetRoot)
            for item in lists[i] {
                try Task.checkCancellation()
                let (record, usedServer) = try await process(
                    item, library: entry.library, job: job, folders: folders, target: target, history: history)
                try history.record(record)
                self.job?.libraries[i].counts.add(record.status, images: record.images)
                note(record, library: entry.library)
                current = nil

                if record.status == .failed {
                    failuresInARow += 1
                    if failuresInARow % 5 == 0, (try? await target.libraries()) == nil {
                        throw ScanHalt(message: "\(server.displayName) stopped answering. Last error: \(record.note ?? "unknown")")
                    }
                    if failuresInARow >= 25 {
                        throw ScanHalt(message: "\(failuresInARow) titles in a row failed. Last error: \(record.note ?? "unknown")")
                    }
                } else if usedServer {
                    failuresInARow = 0
                }

                if usedServer {
                    activity = "Pausing before the next title"
                    try await sleep(self.job?.delaySeconds ?? Preferences.defaultScanTitlePause)
                    activity = nil
                } else {
                    await Task.yield() // lets progress requests in
                }
            }
        }
    }

    private func process(
        _ item: ScanItem, library: ScanLibrary, job: ScanJob,
        folders: AssetFolderIndex, target: any LibraryScanTarget, history: LibraryScanHistory
    ) async throws -> (ScanItemRecord, usedServer: Bool) {
        func record(_ status: ScanItemStatus, images: Int = 0, note: String? = nil) -> ScanItemRecord {
            ScanItemRecord(lib: library.id, item: item.id, title: item.displayTitle, status: status,
                           images: images, note: note, job: job.id, at: Self.now())
        }

        guard let folder = folders.folder(for: item) else { return (record(.noArtwork), false) }
        let images = AssetFolderIndex.images(in: folder, type: item.type).filter { target.accepts($0.slot) }
        guard !images.isEmpty else { return (record(.noArtwork, note: "The asset folder has no usable images."), false) }

        // Already sent by this scan (before a stop, or through another
        // library), or unchanged since an earlier one.
        var sent = 0
        let pending = images.filter { image in
            guard let last = history.image(item: item.id, slot: image.slot), last.print == image.fingerprint else { return true }
            if last.job == job.id {
                if last.lib == library.id { sent += 1 }
                return false
            }
            return !job.onlyChanged
        }
        guard !pending.isEmpty else { return (record(sent > 0 ? .updated : .unchanged, images: sent), false) }

        current = Current(libraryId: library.id, title: item.displayTitle, step: "Finding it in \(server.displayName)",
                          done: 0, total: pending.count)
        let tasks: [ScanTask]
        do {
            tasks = try await attempt(target) { try await target.tasks(for: item, images: pending) }
        } catch let error where !(error is CancellationError) && !(error is ScanHalt) {
            return (record(.failed, images: sent, note: target.describe(error, type: nil)), true)
        }
        let unmatched = pending.count - tasks.count
        current?.total = tasks.count

        var errors: [String] = []
        for (n, task) in tasks.enumerated() {
            if n > 0 { try await sleep(job.imagePause ?? Preferences.defaultScanImagePause) }
            current?.step = task.image.slot.label
            do {
                try await attempt(target) { try await target.send(task, library: library) }
                sent += 1
                try history.record(ScanImageRecord(
                    lib: library.id, item: item.id, slot: task.image.slot.key,
                    print: task.image.fingerprint, job: job.id, at: Self.now()))
            } catch let error where !(error is CancellationError) && !(error is ScanHalt) {
                errors.append("\(task.image.slot.label): \(target.describe(error, type: task.type))")
            }
            current?.done = n + 1
        }

        var notes: [String] = []
        if let first = errors.first {
            notes.append(errors.count > 1 ? "\(errors.count) images failed. \(first)" : first)
        }
        if unmatched > 0 {
            notes.append("\(unmatched) image\(unmatched == 1 ? " has" : "s have") no matching season or episode in \(server.displayName).")
        }
        let status: ScanItemStatus = !errors.isEmpty ? .failed : sent > 0 ? .updated : .unchanged
        return (record(status, images: sent, note: notes.isEmpty ? nil : notes.joined(separator: " ")), true)
    }

    // MARK: - Pacing

    /// Runs one server call. Stopping the scan does not cut a call off
    /// halfway: it runs in its own task and the stop is noticed afterwards.
    private func attempt<T: Sendable>(
        _ target: any LibraryScanTarget, _ call: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        var tries = 0
        var answered = false
        while true {
            try Task.checkCancellation()
            do {
                return try await Task { try await call() }.value
            } catch {
                let failure = target.classify(error)
                switch failure {
                case .item: throw error
                case .refused:
                    throw ScanHalt(message: target.describe(error, type: nil))
                case .busy, .unreachable:
                    // The server is up, yet this call failed twice: it is the
                    // image or title, not the connection.
                    if failure == .unreachable, answered { throw error }
                    guard tries < Self.backoff.count else {
                        throw ScanHalt(message: failure == .busy
                            ? "\(server.displayName) kept answering that it is too busy."
                            : "\(server.displayName) does not answer. \(target.describe(error, type: nil))")
                    }
                    let wait = Self.backoff[tries]
                    tries += 1
                    let before = activity
                    activity = "\(server.displayName) is \(failure == .busy ? "busy" : "not answering"): waiting \(Int(wait)) seconds"
                    logger.warning("Library scan: \(activity ?? "") (\(target.describe(error, type: nil)))")
                    try await sleep(wait)
                    if failure == .unreachable { answered = (try? await target.libraries()) != nil }
                    activity = before
                }
            }
        }
    }

    private func sleep(_ seconds: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func note(_ r: ScanItemRecord, library: ScanLibrary) {
        // Titles without artwork would push everything else out of the list.
        guard r.status != .noArtwork else { return }
        recent.insert(Recent(library: library.name, title: r.title, status: r.status, images: r.images, note: r.note), at: 0)
        if recent.count > 40 { recent.removeLast() }
    }

    private static func now() -> Int { Int(Date().timeIntervalSince1970) }

    // MARK: - Reading

    struct Status: Sendable {
        let job: ScanJob?
        let stopping: Bool
        let activity: String?
        let current: Current?
        let recent: [Recent]
        let runs: [ScanRunSummary]
    }

    func status(address: String) throws -> Status {
        let history = try open(address)
        var j = job
        if let runningSince { j?.activeSeconds += Int(Date().timeIntervalSince(runningSince)) }
        return Status(job: j, stopping: stopping, activity: activity, current: current, recent: recent, runs: history.runs)
    }

    /// Latest results per library: counts by status and the newest date.
    func librarySummary(address: String, library: String) throws -> (counts: ScanCounts, lastAt: Int?) {
        var c = ScanCounts()
        var last: Int?
        for r in try open(address).items[library]?.values.map({ $0 }) ?? [] {
            c.add(r.status, images: r.images)
            last = max(last ?? 0, r.at)
        }
        return (c, last)
    }

    /// Titles of the history, newest first.
    func titles(address: String, library: String?, status: ScanItemStatus?, search: String,
                offset: Int, limit: Int) throws -> (items: [ScanItemRecord], total: Int) {
        let history = try open(address)
        let source = library.map { history.items[$0].map { Array($0.values) } ?? [] } ?? history.items.values.flatMap(\.values)
        let needle = search.lowercased()
        let hits = source
            .filter { (status == nil || $0.status == status) && (needle.isEmpty || $0.title.lowercased().contains(needle)) }
            .sorted { $0.at == $1.at ? $0.title < $1.title : $0.at > $1.at }
        return (Array(hits.dropFirst(offset).prefix(limit)), hits.count)
    }
}

extension ScanJob {
    var counts: ScanCounts { libraries.reduce(ScanCounts()) { $0 + $1.counts } }

    /// A finished scan can be "resumed" to try its failed titles again.
    var canResume: Bool {
        switch state {
        case .stopped, .paused, .interrupted: return true
        case .finished: return counts.failed > 0
        case .listing, .running: return false
        }
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
