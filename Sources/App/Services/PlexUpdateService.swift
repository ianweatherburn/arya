//
//  PlexUpdateService.swift
//  Arya
//
//  Update Plex, as a stateless service behind two endpoints:
//
//    scan(...)   resolves the on-disk asset folder (trying apostrophe
//                variants) and the target Plex libraries, finds the Plex item,
//                scans the assets and returns a candidate task list.
//    upload(...) takes the tasks the user selected in the browser. If a show
//                or movie poster is among them it first removes the "Overlay"
//                label from that show/movie, then uploads one at a time.
//
//  The caller supplies an effective media type (movie or tv).
//

import Foundation
import Logging

struct PlexUpdateService: Sendable {
    let plex: PlexService
    let assetRoot: String
    let logger: Logger

    struct LibraryTarget: Sendable {
        let sectionId: String
        let isUHD: Bool
        var nameSuffix: String { isUHD ? " (4K)" : "" }
    }

    struct CandidateTask: Sendable {
        let taskId: String
        let type: AssetType
        let displayName: String
        let filePath: String
        let ratingKey: String
        let sectionId: String
        /// True when this task targets the 4K library.
        var isUHD: Bool = false
    }

    struct ScanOutcome: Sendable {
        let tasks: [CandidateTask]
        let assetFolder: String
        let warnings: [String]
        /// The matched Plex item per library, "Title (Year)" plus " · 4K".
        var matches: [String] = []
    }

    enum PlexUpdateError: Error, CustomStringConvertible {
        case assetFolderNotFound(String)
        case noAssets(String)
        case notFoundInLibraries([String])
        case collectionNotFound(String, [String])

        var description: String {
            switch self {
            case .assetFolderNotFound(let name):
                return "Asset folder not found for '\(name)' under the asset path."
            case .noAssets(let path):
                return "No uploadable assets found at \(path)."
            case .notFoundInLibraries(let libs):
                let word = libs.count == 1 ? "library" : "libraries"
                return "Not found in Plex \(word): \(libs.joined(separator: ", "))."
            case .collectionNotFound(let name, let libs):
                let word = libs.count == 1 ? "library" : "libraries"
                return "No Plex collection named '\(name)' in the \(libs.joined(separator: " or ")) \(word). " +
                    "Kometa or Plex must have created the collection before its artwork can be updated."
            }
        }
    }

    // MARK: - Folder resolution (apostrophe variants)

    /// `shows` or `movies` sub-path, driven by the already-disambiguated effective type.
    private func libraryPath(forEffectiveType type: MediaType) -> String {
        switch type {
        case .tv:
            return Constants.Media.Types.shows
        case .movie, .collection:
            return Constants.Media.Types.movies
        }
    }

    /// Resolves the on-disk asset folder, trying apostrophe variants, and
    /// returns the first that exists.
    private func resolveAssetFolder(
        effectiveType: MediaType, item: ResolvedItem
    ) throws -> String {
        let libPath = libraryPath(forEffectiveType: effectiveType)
        if let path = AssetFolderResolver.resolve(
            assetRoot: assetRoot, libraryPath: libPath, item: item
        ) {
            logger.debug("Resolved asset folder: \(path)")
            return path
        }
        throw PlexUpdateError.assetFolderNotFound(item.assetFolderName)
    }

    // MARK: - Stage 1: scan

    /// effectiveType is movie or tv, already disambiguated from any collection.
    /// targets are the resolved Plex library slots (standard, optionally +4K).
    func scan(
        server: String, token: String,
        effectiveType: MediaType, item: ResolvedItem,
        targets: [LibraryTarget]
    ) async throws -> ScanOutcome {
        if item.isCollection {
            return try await scanCollection(
                server: server, token: token, effectiveType: effectiveType, item: item, targets: targets
            )
        }
        var warnings: [String] = []

        // Resolve rating keys per target. A library where the title is not
        // found is skipped with a warning; the scan only fails when the title
        // is found in none of the requested libraries. So a 4K-only title
        // still updates, and a missing 4K copy no longer blocks the standard
        // one.
        var resolved: [(target: LibraryTarget, ratingKey: String)] = []
        var missing: [String] = []

        // The user may override the title / year for the Plex lookup only.
        let searchTitle = item.searchTitle ?? item.title
        let searchYear = item.searchYear ?? item.year
        if item.searchTitle != nil || item.searchYear != nil {
            logger.info("Plex search override: '\(searchTitle)' year '\(searchYear)' for \(item.plexTitle)")
        }

        for target in targets {
            if let match = try await plex.searchMedia(
                server: server, token: token, sectionId: target.sectionId,
                title: searchTitle, year: searchYear, tmdbId: String(item.tmdbId),
                searchType: effectiveType
            ) {
                resolved.append((target, match.ratingKey))
                if !match.otherRatingKeys.isEmpty {
                    let library = target.isUHD ? "4K" : "standard"
                    let count = match.otherRatingKeys.count
                    let others = match.otherRatingKeys.joined(separator: ", ")
                    let gone = match.othersMissingFiles == count
                        ? (count == 1 ? " Its file no longer exists, so it is" : " Their files no longer exist, so they are")
                            + " probably left over from a replaced file: empty the library's trash in Plex to remove "
                            + (count == 1 ? "it." : "them.")
                        : ""
                    warnings.append(
                        "The \(library) Plex library has \(count + 1) items for this title. "
                        + "Updating ratingKey \(match.ratingKey), not \(others).\(gone)"
                    )
                    logger.notice("Plex duplicates for tmdb-\(item.tmdbId) in section \(target.sectionId): using \(match.ratingKey), skipping \(others)")
                }
            } else {
                missing.append(target.isUHD ? "4K" : "standard")
            }
        }

        guard !resolved.isEmpty else {
            throw PlexUpdateError.notFoundInLibraries(missing)
        }
        for name in missing {
            warnings.append("Not found in the \(name) Plex library; skipped.")
        }

        // Name the matched Plex items so the user can confirm them before
        // uploading. Best-effort: a failed lookup just omits the line.
        var matches: [String] = []
        for entry in resolved {
            if let name = try? await plex.itemDisplayName(
                server: server, token: token, ratingKey: entry.ratingKey
            ) {
                matches.append(entry.target.isUHD ? "\(name) · 4K" : name)
            }
        }

        // Resolve and scan the asset folder.
        let assetFolder = try resolveAssetFolder(effectiveType: effectiveType, item: item)
        let scanner = AssetScanner(metadataPath: assetFolder)
        let assets = scanner.scanAssets()

        guard !assets.isEmpty else {
            throw PlexUpdateError.noAssets(assetFolder)
        }

        // Build the candidate task list.
        var tasks: [CandidateTask] = []
        let isMovie = (effectiveType == .movie || effectiveType == .collection)

        for entry in resolved {
            let firstTaskIndex = tasks.count
            defer {
                // Tag everything this target produced with its library kind.
                for i in firstTaskIndex..<tasks.count { tasks[i].isUHD = entry.target.isUHD }
            }
            let target = entry.target
            let mainRatingKey = entry.ratingKey
            let suffix = target.nameSuffix
            let kindWord = isMovie ? "Movie" : "Show"

            if let posterPath = scanner.findPoster(in: assets) {
                tasks.append(CandidateTask(
                    taskId: UUID().uuidString,
                    type: isMovie ? .moviePoster : .showPoster,
                    displayName: "\(kindWord) Poster\(suffix)",
                    filePath: posterPath, ratingKey: mainRatingKey, sectionId: target.sectionId
                ))
            }
            if let backdropPath = scanner.findBackdrop(in: assets) {
                tasks.append(CandidateTask(
                    taskId: UUID().uuidString,
                    type: isMovie ? .movieBackdrop : .showBackdrop,
                    displayName: "\(kindWord) Backdrop\(suffix)",
                    filePath: backdropPath, ratingKey: mainRatingKey, sectionId: target.sectionId
                ))
            }
            if let logoPath = scanner.findLogo(in: assets) {
                tasks.append(CandidateTask(
                    taskId: UUID().uuidString,
                    type: .logo,
                    displayName: "\(kindWord) Logo\(suffix)",
                    filePath: logoPath, ratingKey: mainRatingKey, sectionId: target.sectionId
                ))
            }
            if let squareArtPath = scanner.findSquareArt(in: assets) {
                tasks.append(CandidateTask(
                    taskId: UUID().uuidString,
                    type: .squareArt,
                    displayName: "\(kindWord) Square Art\(suffix)",
                    filePath: squareArtPath, ratingKey: mainRatingKey, sectionId: target.sectionId
                ))
            }

            // TV: season posters and episode title cards.
            if effectiveType == .tv {
                let seasons = try await plex.getSeasons(
                    server: server, token: token, showRatingKey: mainRatingKey
                )

                for (seasonNum, filePath) in scanner.findSeasonPosters(in: assets) {
                    if let season = seasons.first(where: { $0.index == seasonNum }) {
                        tasks.append(CandidateTask(
                            taskId: UUID().uuidString,
                            type: .seasonPoster,
                            displayName: "Season \(String(format: "%02d", seasonNum)) Poster\(suffix)",
                            filePath: filePath, ratingKey: season.ratingKey, sectionId: target.sectionId
                        ))
                    }
                }

                let episodeCards = scanner.findEpisodeTitleCards(in: assets)
                var episodesBySeason: [Int: [PlexEpisode]] = [:]
                for season in seasons where episodeCards.contains(where: { $0.season == season.index }) {
                    episodesBySeason[season.index] = try await plex.getEpisodes(
                        server: server, token: token, seasonRatingKey: season.ratingKey
                    )
                }

                for (seasonNum, episodeNum, filePath) in episodeCards {
                    if let episodes = episodesBySeason[seasonNum],
                       let episode = episodes.first(where: { $0.index == episodeNum }) {
                        tasks.append(CandidateTask(
                            taskId: UUID().uuidString,
                            type: .episodeTitleCard,
                            displayName: "S\(String(format: "%02d", seasonNum))E\(String(format: "%02d", episodeNum))\(suffix)",
                            filePath: filePath, ratingKey: episode.ratingKey, sectionId: target.sectionId
                        ))
                    }
                }
            }
        }

        return ScanOutcome(tasks: tasks, assetFolder: assetFolder, warnings: warnings, matches: matches)
    }

    // MARK: - Stage 1 (collections)

    /// Collections: the Plex item is a collection (found by name, not by
    /// TMDB id), the asset folder is the plain collection name wherever it
    /// lives, and only collection-level artwork applies (poster, background,
    /// logo, square art). No Overlay label handling: Kometa applies that
    /// label to shows and movies only.
    private func scanCollection(
        server: String, token: String,
        effectiveType: MediaType, item: ResolvedItem,
        targets: [LibraryTarget]
    ) async throws -> ScanOutcome {
        var warnings: [String] = []
        var resolved: [(target: LibraryTarget, ratingKey: String)] = []
        var missing: [String] = []

        for target in targets {
            if let ratingKey = try await plex.searchCollection(
                server: server, token: token, sectionId: target.sectionId, name: item.title
            ) {
                resolved.append((target, ratingKey))
            } else {
                missing.append(target.isUHD ? "4K" : "standard")
            }
        }
        guard !resolved.isEmpty else {
            throw PlexUpdateError.collectionNotFound(item.title, missing)
        }
        for name in missing {
            warnings.append("Collection not found in the \(name) Plex library; skipped.")
        }

        let preferred = effectiveType == .tv ? Constants.Media.Types.shows : Constants.Media.Types.movies
        guard let assetFolder = AssetFolderResolver.resolveCollection(
            assetRoot: assetRoot, item: item, preferredLibrary: preferred
        ) else {
            throw PlexUpdateError.assetFolderNotFound(item.assetFolderName)
        }
        let scanner = AssetScanner(metadataPath: assetFolder)
        let assets = scanner.scanAssets()
        guard !assets.isEmpty else {
            throw PlexUpdateError.noAssets(assetFolder)
        }

        var tasks: [CandidateTask] = []
        for entry in resolved {
            let target = entry.target
            let suffix = target.nameSuffix
            let slots: [(AssetType, String, String?)] = [
                (.collectionPoster, "Collection Poster", scanner.findPoster(in: assets)),
                (.collectionBackdrop, "Collection Backdrop", scanner.findBackdrop(in: assets)),
                (.logo, "Collection Logo", scanner.findLogo(in: assets)),
                (.squareArt, "Collection Square Art", scanner.findSquareArt(in: assets))
            ]
            for (type, label, path) in slots {
                guard let path else { continue }
                tasks.append(CandidateTask(
                    taskId: UUID().uuidString, type: type, displayName: "\(label)\(suffix)",
                    filePath: path, ratingKey: entry.ratingKey, sectionId: target.sectionId,
                    isUHD: target.isUHD
                ))
            }
        }
        return ScanOutcome(tasks: tasks, assetFolder: assetFolder, warnings: warnings)
    }

    // MARK: - Stage 3: upload

    struct UploadResult: Sendable {
        let taskId: String
        let displayName: String
        let success: Bool
        let error: String?
    }

    struct UploadOutcome: Sendable {
        let results: [UploadResult]
        let overlayRemoved: Bool
    }

    /// Uploads the selected tasks. Before uploading a show or movie poster the
    /// "Overlay" label is removed from that show/movie.
    func upload(
        server: String, token: String, tasks selected: [CandidateTask]
    ) async -> UploadOutcome {
        var overlayRemoved = false

        // Overlay removal precedes poster uploads.
        //
        // The "Overlay" label is only ever applied at the show or movie level,
        // never to seasons or episodes, so only those two task types can
        // require removal. The filter has to be on the loop itself, not merely
        // a "does this batch contain a poster?" precondition: the previous
        // version gated on that precondition and then iterated *every*
        // selected task, which issued one metadata GET per season poster and
        // per episode title card. A show with several seasons therefore made
        // hundreds of pointless sequential round trips before the first upload
        // began, with the UI showing nothing but a spinner. That is what read
        // as the app hanging on large shows.
        let overlayTypes: Set<AssetType> = [.showPoster, .moviePoster]
        let imageExtensions: Set<String> = ["png", "jpg", "jpeg"]

        // De-duplicate (sectionId, ratingKey) pairs. In practice this is one
        // pair per library target (standard, and optionally 4K).
        var seen = Set<String>()
        for task in selected where overlayTypes.contains(task.type) {
            guard !task.sectionId.isEmpty, !task.ratingKey.isEmpty else { continue }
            let ext = (task.filePath as NSString).pathExtension.lowercased()
            guard imageExtensions.contains(ext) else { continue }

            let key = "\(task.sectionId)|\(task.ratingKey)"
            guard seen.insert(key).inserted else { continue }

            do {
                let removed = try await plex.removeOverlayLabelIfPresent(
                    server: server, token: token,
                    sectionId: task.sectionId, ratingKey: task.ratingKey
                )
                overlayRemoved = overlayRemoved || removed
            } catch {
                logger.warning("Failed to remove Overlay label for \(task.ratingKey): \(error.localizedDescription)")
            }
        }

        // Sequential uploads.
        var results: [UploadResult] = []
        for task in selected {
            do {
                try await send(server: server, token: token, task: task)
                results.append(UploadResult(taskId: task.taskId, displayName: task.displayName, success: true, error: nil))
            } catch {
                results.append(UploadResult(
                    taskId: task.taskId, displayName: task.displayName,
                    success: false, error: error.localizedDescription
                ))
            }
        }

        return UploadOutcome(results: results, overlayRemoved: overlayRemoved)
    }

    /// Uploads one asset into its Plex slot. No Overlay handling: see upload().
    func send(server: String, token: String, task: CandidateTask) async throws {
        switch task.type {
        case .showPoster, .moviePoster, .seasonPoster, .episodeTitleCard, .collectionPoster:
            try await plex.uploadPoster(
                server: server, token: token,
                ratingKey: task.ratingKey, posterPath: task.filePath
            )
        case .showBackdrop, .movieBackdrop, .collectionBackdrop:
            try await plex.uploadBackdrop(
                server: server, token: token,
                ratingKey: task.ratingKey, backdropPath: task.filePath
            )
        case .logo:
            try await plex.uploadLogo(
                server: server, token: token,
                ratingKey: task.ratingKey, logoPath: task.filePath
            )
        case .squareArt:
            try await plex.uploadSquareArt(
                server: server, token: token,
                ratingKey: task.ratingKey, squareArtPath: task.filePath
            )
        }
    }
}

// MARK: - Resolved item

/// Minimal item identity used by the update service, decoupled from the TMDB
/// search DTO so the service has no web dependency.
struct ResolvedItem: Sendable {
    let tmdbId: Int
    let title: String
    let year: String
    /// A TMDB collection. Its asset folder is the collection name alone
    /// ("The Lord of the Rings Collection"), with no year or {tmdb-ID}:
    /// Kometa looks collection assets up by the collection's name.
    var isCollection: Bool = false
    /// Optional Plex-lookup overrides (see PlexScanRequest). nil = use
    /// title / year; searchYear "" = search without a year.
    var searchTitle: String? = nil
    var searchYear: String? = nil

    var plexTitle: String {
        let yearPart = year.isEmpty ? "" : " (\(year))"
        return "\(title)\(yearPart) {tmdb-\(tmdbId)}"
    }

    /// The asset folder name: "Title (Year) {tmdb-ID}" for movies and shows,
    /// the plain collection name for collections.
    var assetFolderName: String {
        (isCollection ? title : plexTitle).toFileSystemSafe
    }
}
