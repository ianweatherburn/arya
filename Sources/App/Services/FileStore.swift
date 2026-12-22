//
//  FileStore.swift
//  Arya
//
//  Writes artwork under a single fixed bind mount, ASSET_PATH, with
//  unique-filename collision handling and atomic writes.
//

import Foundation

struct FileStore: Sendable {
    /// The single read-write root (ASSET_PATH). TMDB downloads are written
    /// under here, and the Plex upload scanner reads asset folders from the
    /// same root.
    let rootPath: String

    private var rootURL: URL { URL(fileURLWithPath: rootPath) }

    enum FileStoreError: Error, CustomStringConvertible {
        case rootNotWritable(String)

        var description: String {
            switch self {
            case .rootNotWritable(let path):
                return "ASSET_PATH '\(path)' is not writable by the container user. " +
                       "Check the bind mount and that PUID/PGID match the host folder owner."
            }
        }
    }

    /// Writes data under the root, optionally in a subdirectory. By default a
    /// non-colliding filename is chosen (poster_1.png ...); with overwrite the
    /// exact filename is replaced, which Mediux downloads need because the
    /// Plex scanner only recognises exact names such as S01E01.jpg.
    /// Returns the final absolute path.
    func writeFile(data: Data, filename: String, subdirectory: String? = nil, overwrite: Bool = false) throws -> URL {
        let fm = FileManager.default

        var targetDirectory = rootURL
        if let subdirectory, !subdirectory.isEmpty {
            targetDirectory = rootURL.appendingPathComponent(subdirectory)
        }

        try fm.createDirectory(at: targetDirectory, withIntermediateDirectories: true)

        let finalURL = overwrite
            ? targetDirectory.appendingPathComponent(filename)
            : findUniqueFilename(in: targetDirectory, filename: filename)
        try data.write(to: finalURL, options: [.atomic])
        return finalURL
    }

    private func findUniqueFilename(in directory: URL, filename: String) -> URL {
        let fm = FileManager.default
        let fileBase = (filename as NSString).deletingPathExtension
        let fileExtension = (filename as NSString).pathExtension

        var targetURL = directory.appendingPathComponent(filename)
        var counter = 1

        while fm.fileExists(atPath: targetURL.path) {
            let newFilename: String
            if fileExtension.isEmpty {
                newFilename = "\(fileBase)_\(counter)"
            } else {
                newFilename = "\(fileBase)_\(counter).\(fileExtension)"
            }
            targetURL = directory.appendingPathComponent(newFilename)
            counter += 1
        }
        return targetURL
    }

    /// Verifies the root exists and is writable; intended to be called at boot
    /// so a misconfigured mount fails fast with a clear message.
    func verifyWritable() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: rootPath) {
            try fm.createDirectory(atPath: rootPath, withIntermediateDirectories: true)
        }
        guard fm.isWritableFile(atPath: rootPath) else {
            throw FileStoreError.rootNotWritable(rootPath)
        }
    }
}

// MARK: - Save conflicts (shared by TMDB and Mediux saves)

/// What to do when a save targets an asset name that already exists.
/// "ask" makes the endpoint reply 409 (DownloadConflictResponse) and save
/// nothing, so the UI can ask Overwrite / Keep both / Cancel.
enum SaveConflictMode: String, Sendable {
    case ask, overwrite, duplicate

    /// Parses the request's onConflict (default "ask"); the "always
    /// overwrite" preference turns "ask" into "overwrite". nil when invalid.
    static func resolve(_ raw: String?, alwaysOverwrite: Bool) -> SaveConflictMode? {
        guard let mode = SaveConflictMode(rawValue: (raw ?? "ask").lowercased()) else {
            return nil
        }
        return (mode == .ask && alwaysOverwrite) ? .overwrite : mode
    }
}

extension FileStore {
    /// Names of `<baseName>.png|jpg|jpeg` (any case) directly in `folder`.
    /// Numbered copies such as poster_1.jpg are not counted: they never clash
    /// with the exact name being written.
    static func existingAssetFiles(in folder: URL, baseName: String) -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            return []
        }
        let wanted = Set(["png", "jpg", "jpeg"].map { "\(baseName.lowercased()).\($0)" })
        return names.filter { wanted.contains($0.lowercased()) }.sorted()
    }

    /// Before an overwrite: removes same-name files in other formats
    /// (poster.png when saving poster.jpg) so exactly one file holds the
    /// slot. The file with the target name is replaced atomically by
    /// writeFile(overwrite: true).
    static func removeForOverwrite(_ existing: [String], keeping fileName: String, in folder: URL) throws {
        for name in existing where name != fileName {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
