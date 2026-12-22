//
//  AssetModels.swift
//  Arya
//
//  Asset types and the AssetScanner, which finds the artwork on disk that
//  Update Plex and Update Silo can send for a title.
//

import Foundation

// MARK: - Asset Type

enum AssetType: String, Codable, Sendable {
    case showPoster = "Show Poster"
    case showBackdrop = "Show Backdrop"
    case moviePoster = "Movie Poster"
    case movieBackdrop = "Movie Backdrop"
    case seasonPoster = "Season Poster"
    case episodeTitleCard = "Episode Title Card"
    case logo = "Logo"
    case squareArt = "Square Art"
    case collectionPoster = "Collection Poster"
    case collectionBackdrop = "Collection Backdrop"
}

// MARK: - Asset Upload Task

struct AssetUploadTask: Identifiable, Sendable {
    let id = UUID()
    let type: AssetType
    let filePath: String
    let ratingKey: String
    let displayName: String
    var status: UploadStatus = .pending
    var error: String?

    enum UploadStatus: Sendable {
        case pending
        case uploading
        case completed
        case failed
    }
}

// MARK: - Asset Scanner

struct AssetScanner: Sendable {
    let metadataPath: String

    /// Scan directory for all asset files (recursively), keyed by relative path.
    func scanAssets() -> [String: String] {
        var assets: [String: String] = [:]
        let fileManager = FileManager.default

        guard let enumerator = fileManager.enumerator(atPath: metadataPath) else {
            return assets
        }

        while let file = enumerator.nextObject() as? String {
            let fullPath = "\(metadataPath)/\(file)"

            // Skip directories
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: fullPath, isDirectory: &isDirectory),
                  !isDirectory.boolValue else {
                continue
            }

            // Check if it's an image file
            let fileExtension = (file as NSString).pathExtension.lowercased()
            guard ["png", "jpg", "jpeg"].contains(fileExtension) else {
                continue
            }

            // Store with relative path as key
            assets[file] = fullPath
        }

        return assets
    }

    // MARK: Selection rule
    //
    // When several files could serve the same slot (poster.png from TMDB and
    // poster.jpg from Mediux, or poster.jpg and poster_1.jpg after a repeat
    // download), the most recently written file wins: it is the one the user
    // chose last. PNG breaks an exact tie.

    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg"]

    private func modificationDate(_ path: String) -> Date {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        return (attrs?[.modificationDate] as? Date) ?? .distantPast
    }

    private func newest(_ paths: [String]) -> String? {
        paths.max { a, b in
            let da = modificationDate(a), db = modificationDate(b)
            if da != db { return da < db }
            // Tie: prefer PNG (it sorts as the "larger" element).
            let aPNG = a.lowercased().hasSuffix(".png"), bPNG = b.lowercased().hasSuffix(".png")
            if aPNG != bPNG { return !aPNG }
            return a > b
        }
    }

    /// Top-level files (no sub-folder) whose name starts with one of the
    /// prefixes and has an image extension.
    private func rootCandidates(in assets: [String: String], prefixes: [String]) -> [String] {
        assets.compactMap { key, fullPath in
            guard !key.contains("/") else { return nil }
            let ext = (key as NSString).pathExtension.lowercased()
            guard Self.imageExtensions.contains(ext),
                  prefixes.contains(where: { key.hasPrefix($0) }) else { return nil }
            return fullPath
        }
    }

    /// Show or movie poster.
    func findPoster(in assets: [String: String], prefix: String = "poster") -> String? {
        newest(rootCandidates(in: assets, prefixes: [prefix]))
    }

    /// Backdrop: TMDB downloads write background.*, Mediux writes backdrop.*.
    func findBackdrop(in assets: [String: String]) -> String? {
        newest(rootCandidates(in: assets, prefixes: ["background", "backdrop", "fanart"]))
    }

    func findLogo(in assets: [String: String]) -> String? {
        newest(rootCandidates(in: assets, prefixes: ["logo", "clearLogo"]))
    }

    func findSquareArt(in assets: [String: String]) -> String? {
        newest(rootCandidates(in: assets, prefixes: ["squareArt"]))
    }

    /// Season posters at the top level of the title folder ("Season01.jpg",
    /// "season01-poster.png"). Title cards live in "Season 01/", not these.
    /// Case-insensitive.
    func findSeasonPosters(in assets: [String: String]) -> [(seasonNumber: Int, filePath: String)] {
        let pattern = #"^season(\d{2,3})(?:-poster)?\.(png|jpg|jpeg)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }

        var bySeason: [Int: [String]] = [:]
        for (file, fullPath) in assets {
            guard let match = regex.firstMatch(in: file, range: NSRange(file.startIndex..., in: file)),
                  let seasonRange = Range(match.range(at: 1), in: file),
                  let seasonNum = Int(file[seasonRange]) else { continue }
            bySeason[seasonNum, default: []].append(fullPath)
        }

        return bySeason.compactMap { season, paths in
            newest(paths).map { (seasonNumber: season, filePath: $0) }
        }
        .sorted { $0.seasonNumber < $1.seasonNumber }
    }

    /// Episode title cards named like "S01E01.jpg", at any depth (the Mediux
    /// layout keeps them in "Season 01/", which Kometa reads).
    func findEpisodeTitleCards(in assets: [String: String]) -> [(season: Int, episode: Int, filePath: String)] {
        let pattern = #"^S(\d{2,3})E(\d{2,3})\.(png|jpg|jpeg)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }

        var byEpisode: [String: (season: Int, episode: Int, paths: [String])] = [:]
        for (file, fullPath) in assets {
            let fileName = (file as NSString).lastPathComponent
            guard let match = regex.firstMatch(in: fileName, range: NSRange(fileName.startIndex..., in: fileName)),
                  let seasonRange = Range(match.range(at: 1), in: fileName),
                  let episodeRange = Range(match.range(at: 2), in: fileName),
                  let seasonNum = Int(fileName[seasonRange]),
                  let episodeNum = Int(fileName[episodeRange]) else { continue }
            let key = "\(seasonNum)x\(episodeNum)"
            byEpisode[key, default: (season: seasonNum, episode: episodeNum, paths: [])].paths.append(fullPath)
        }

        return byEpisode.values.compactMap { entry in
            newest(entry.paths).map { (season: entry.season, episode: entry.episode, filePath: $0) }
        }
        .sorted { a, b in a.season == b.season ? a.episode < b.episode : a.season < b.season }
    }
}
