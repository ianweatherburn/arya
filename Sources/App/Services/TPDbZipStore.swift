//
//  TPDbZipStore.swift
//  Arya
//
//  ThePosterDB ZIP import. A signed-in ThePosterDB user can download any set
//  as a ZIP; uploading it here needs no scraping at all, which is what
//  ThePosterDB's terms ask for. The archive is unpacked with `unzip -j`
//  (flat, so no entry can write outside its folder) into a temporary folder,
//  and its files are listed with their names parsed the same way as poster
//  cards: "Breaking Bad (2008) - Season 1.jpg", "Dune (2021).jpg",
//  "The Lord of the Rings Collection.jpg".
//
//  Imports are kept for `keepFor` (then swept), so the user can review the
//  files and save some or all of them.
//

import Foundation

struct TPDbZipFile: Codable, Sendable {
    let index: Int
    let fileName: String
    /// The file name without extension.
    let title: String
    let baseTitle: String
    let name: String
    let year: Int?
    let season: Int?
    let kind: TPDbAssetKind
    /// "show" when the name has a season, "collection" when it has no year,
    /// otherwise "title" (a movie poster or a show cover).
    let guess: String
    let size: Int
}

struct TPDbZipImport: Codable, Sendable {
    let id: String
    let originalName: String
    let files: [TPDbZipFile]
}

enum TPDbZipError: Error, CustomStringConvertible {
    case tooLarge(Int)
    case notAZip(String)
    case noImages
    case expired
    case badIndex

    var description: String {
        switch self {
        case .tooLarge(let mb): return "The ZIP is too large to import (more than \(mb) MB unpacked)."
        case .notAZip(let detail): return "That file could not be read as a ZIP: \(detail)"
        case .noImages: return "The ZIP has no JPEG, PNG or WebP images."
        case .expired: return "This ZIP import has expired. Upload the ZIP again."
        case .badIndex: return "That file is not in this ZIP."
        }
    }
}

actor TPDbZipStore {
    static let maxUploadBytes = 1_000 * 1024 * 1024        // 1 GB upload
    static let maxUnpackedBytes = 3_000 * 1024 * 1024      // 3 GB unpacked
    static let maxFiles = 1_000
    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp"]

    private let root: URL
    private let unzipPath: String
    private let keepFor: TimeInterval = 3 * 60 * 60
    private var imports: [String: (info: TPDbZipImport, dir: URL, at: Date)] = [:]

    init(unzipPath: String = "/usr/bin/unzip") {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("tpdb-zips", isDirectory: true)
        self.unzipPath = unzipPath
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// A fresh path for an upload to be streamed to.
    func newUploadPath() -> URL {
        sweep()
        return root.appendingPathComponent("upload-\(UUID().uuidString).zip")
    }

    /// Unpacks an uploaded ZIP and lists its images. The ZIP file itself is
    /// removed afterwards.
    func importZip(at zipURL: URL, originalName: String) async throws -> TPDbZipImport {
        defer { try? FileManager.default.removeItem(at: zipURL) }
        sweep()

        let total = try await unpackedSize(zipURL)
        guard total <= Self.maxUnpackedBytes else { throw TPDbZipError.tooLarge(Self.maxUnpackedBytes / 1024 / 1024) }

        let id = UUID().uuidString.lowercased()
        let dir = root.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            _ = try await run(["-qq", "-j", "-o", zipURL.path, "-d", dir.path])
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }

        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let images = names
            .filter { name in
                !name.hasPrefix(".") && !name.hasPrefix("._")
                    && Self.imageExtensions.contains((name as NSString).pathExtension.lowercased())
            }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .prefix(Self.maxFiles)

        var files: [TPDbZipFile] = []
        for (i, fileName) in images.enumerated() {
            let stem = (fileName as NSString).deletingPathExtension
            let parsed = TPDbParser.parseTitle(TPDbParser.clean(stem))
            let attrs = try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(fileName).path)
            let guess = parsed.season != nil ? "show" : (parsed.year == nil ? "collection" : "title")
            files.append(TPDbZipFile(
                index: i, fileName: fileName, title: TPDbParser.clean(stem), baseTitle: parsed.base,
                name: parsed.name, year: parsed.year, season: parsed.season,
                kind: parsed.season != nil ? .seasonPoster : .poster,
                guess: guess, size: (attrs?[.size] as? NSNumber)?.intValue ?? (attrs?[.size] as? Int) ?? 0
            ))
        }
        guard !files.isEmpty else {
            try? FileManager.default.removeItem(at: dir)
            throw TPDbZipError.noImages
        }
        let info = TPDbZipImport(id: id, originalName: originalName, files: files)
        imports[id] = (info, dir, Date())
        return info
    }

    /// The unpacked file for one entry of an import.
    func file(_ id: String, index: Int) throws -> (url: URL, entry: TPDbZipFile) {
        guard let imp = imports[id] else { throw TPDbZipError.expired }
        guard let entry = imp.info.files.first(where: { $0.index == index }) else { throw TPDbZipError.badIndex }
        imports[id]?.at = Date() // in use: keep it a while longer
        return (imp.dir.appendingPathComponent(entry.fileName), entry)
    }

    func discard(_ id: String) {
        guard let imp = imports.removeValue(forKey: id) else { return }
        try? FileManager.default.removeItem(at: imp.dir)
    }

    static func isSafeId(_ id: String) -> Bool {
        UUID(uuidString: id) != nil
    }

    // MARK: Helpers

    private func sweep() {
        let now = Date()
        for (id, imp) in imports where now.timeIntervalSince(imp.at) > keepFor {
            try? FileManager.default.removeItem(at: imp.dir)
            imports[id] = nil
        }
        // Uploads left behind by an interrupted request.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names where name.hasPrefix("upload-") {
            let url = root.appendingPathComponent(name)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let modified = attrs[.modificationDate] as? Date, now.timeIntervalSince(modified) > keepFor {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// Total unpacked size from `unzip -l`'s last line ("  123456   7 files").
    private func unpackedSize(_ zipURL: URL) async throws -> Int {
        let listing = try await run(["-l", zipURL.path])
        let last = listing.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        let first = last.split(separator: " ").first.map(String.init) ?? ""
        guard let bytes = Int(first) else { throw TPDbZipError.notAZip("no file list") }
        return bytes
    }

    /// Runs unzip off the cooperative pool; returns stdout.
    private func run(_ arguments: [String]) async throws -> String {
        let path = unzipPath
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                let out = Pipe()
                let err = Pipe()
                process.standardOutput = out
                process.standardError = err
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: TPDbZipError.notAZip("could not run unzip at \(path): \(error.localizedDescription)"))
                    return
                }
                let outData = out.fileHandleForReading.readDataToEndOfFile()
                let errData = err.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                // unzip exits 1 for warnings (e.g. odd file names) with files extracted.
                guard process.terminationStatus == 0 || process.terminationStatus == 1 else {
                    let detail = String(data: errData, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    continuation.resume(throwing: TPDbZipError.notAZip(detail.isEmpty
                        ? "unzip exited with \(process.terminationStatus)" : detail))
                    return
                }
                continuation.resume(returning: String(data: outData, encoding: .utf8) ?? "")
            }
        }
    }
}
