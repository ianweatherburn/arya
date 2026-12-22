//
//  LibraryScanHistory.swift
//  Arya
//
//  The full library scan's memory, kept next to config.json:
//
//    library-scan/<server>_<host>_<port>/job.json       the latest scan and
//                                                       short past summaries
//    library-scan/<server>_<host>_<port>/history.jsonl  one line per image
//                                                       sent and per title
//                                                       finished
//
//  history.jsonl is only appended to while a scan runs, and each image is
//  written the moment the server accepts it, so a crash or restart loses at
//  most the image in flight. The last line for a title or image wins; the
//  file is rewritten without superseded lines when a scan starts.
//
//  Used only from inside the LibraryScanRunner actor.
//

import Foundation

/// A title's latest result in one library.
struct ScanItemRecord: Codable, Sendable {
    let lib: String
    let item: String
    let title: String
    let status: ScanItemStatus
    /// Images sent in that scan.
    let images: Int
    let note: String?
    let job: String
    let at: Int
}

/// The image last accepted by the server for a slot.
struct ScanImageRecord: Codable, Sendable {
    let lib: String
    let item: String
    let slot: String
    let print: String
    let job: String
    let at: Int
}

struct ScanRunSummary: Codable, Sendable {
    let id: String
    let startedAt: Int
    let endedAt: Int
    let state: ScanState
    let libraries: [String]
    let counts: ScanCounts
}

final class LibraryScanHistory {
    private struct Line: Codable {
        var t: ScanItemRecord?
        var i: ScanImageRecord?
    }
    private struct JobFile: Codable {
        var job: ScanJob?
        var runs: [ScanRunSummary]
    }

    let address: String
    private let directory: URL
    private var handle: FileHandle?

    /// library id -> item id -> latest result
    private(set) var items: [String: [String: ScanItemRecord]] = [:]
    /// item id -> slot -> latest image. Not per library: Silo lists one title
    /// in several libraries, and its artwork only needs sending once.
    private var images: [String: [String: ScanImageRecord]] = [:]
    private(set) var runs: [ScanRunSummary] = []
    private(set) var job: ScanJob?

    init(root: URL, server: ScanServer, address: String) throws {
        self.address = address
        self.directory = root.appendingPathComponent("\(server.rawValue)_\(Self.slug(address))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        if let data = try? Data(contentsOf: jobURL), let file = try? JSONDecoder().decode(JobFile.self, from: data) {
            job = file.job
            runs = file.runs
        }
        if let data = try? Data(contentsOf: historyURL) {
            let decoder = JSONDecoder()
            for raw in data.split(separator: 0x0A) {
                // A line cut short by a crash is skipped.
                guard let line = try? decoder.decode(Line.self, from: Data(raw)) else { continue }
                if let r = line.t { items[r.lib, default: [:]][r.item] = r }
                if let r = line.i { images[r.item, default: [:]][r.slot] = r }
            }
        }
    }

    deinit { try? handle?.close() }

    private var jobURL: URL { directory.appendingPathComponent("job.json") }
    private var historyURL: URL { directory.appendingPathComponent("history.jsonl") }

    /// "http://192.168.1.20:8090/" -> "192.168.1.20_8090"
    static func slug(_ address: String) -> String {
        var s = address.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        while s.hasSuffix("/") { s.removeLast() }
        let safe = s.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") ? $0 : "_" }
        return safe.isEmpty ? "server" : String(safe)
    }

    // MARK: Job

    func save(job: ScanJob) throws {
        self.job = job
        try writeJobFile()
    }

    func save(run: ScanRunSummary) throws {
        runs.removeAll { $0.id == run.id }
        runs.insert(run, at: 0)
        runs = Array(runs.prefix(20))
        try writeJobFile()
    }

    private func writeJobFile() throws {
        try JSONEncoder().encode(JobFile(job: job, runs: runs)).write(to: jobURL, options: .atomic)
    }

    // MARK: History

    func image(item: String, slot: ScanSlot) -> ScanImageRecord? { images[item]?[slot.key] }

    func record(_ r: ScanImageRecord) throws {
        images[r.item, default: [:]][r.slot] = r
        try append(Line(t: nil, i: r))
    }

    func record(_ r: ScanItemRecord) throws {
        items[r.lib, default: [:]][r.item] = r
        try append(Line(t: r, i: nil))
    }

    private func append(_ line: Line) throws {
        if handle == nil { try compact() }
        var data = try JSONEncoder().encode(line)
        data.append(0x0A)
        try handle?.write(contentsOf: data)
    }

    /// Rewrites the file with the current entries only and opens it for
    /// appending. Also clears any line a crash cut short.
    func compact() throws {
        try handle?.close()
        handle = nil
        let encoder = JSONEncoder()
        var data = Data()
        for r in items.values.flatMap(\.values) { data += try encoder.encode(Line(t: r, i: nil)); data.append(0x0A) }
        for r in images.values.flatMap(\.values) { data += try encoder.encode(Line(t: nil, i: r)); data.append(0x0A) }
        try data.write(to: historyURL, options: .atomic)
        let h = try FileHandle(forWritingTo: historyURL)
        try h.seekToEnd()
        handle = h
    }
}
