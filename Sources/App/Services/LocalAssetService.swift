//
//  LocalAssetService.swift
//  Arya
//
//  Read-only view of the artwork already on disk for a title, backing the
//  "Show Local" panel. Nothing here writes to ASSET_PATH.
//
//  The listing is built fresh from the filesystem on every request (no
//  caching), so it always reflects what is on disk, including files added
//  moments ago by a download.
//
//  Categorisation mirrors the AssetScanner that Update Plex uses, but lists
//  *every* matching file rather than only the one the scanner picks. This
//  matters when the user chose "Keep both" on a download: the copy lands as
//  poster_1.jpg alongside poster.jpg. Each file carries `selected: true`
//  when it is the one Update Plex would upload, so the UI can mark it.
//

import Foundation

// MARK: - Folder resolution (shared with PlexUpdateService)

enum AssetFolderResolver {
    /// Where collection folders may live. Kometa finds a collection's assets
    /// by name anywhere in its asset directories, and people lay those out
    /// differently: inside the movies (or shows) library folder, in a
    /// separate Collections folder, or at the top level. Searched in order.
    static let collectionLibraryPaths = [
        Constants.Media.Types.movies,
        Constants.Media.Types.shows,
        Constants.Media.Types.collections,
        "Collections",
        ""
    ]

    /// Returns the first existing folder for the item under
    /// `<assetRoot>/<libraryPath>/`, trying apostrophe variants.
    /// nil when none exists. An empty libraryPath means
    /// the asset root itself.
    static func resolve(assetRoot: String, libraryPath: String, item: ResolvedItem) -> String? {
        let fm = FileManager.default
        let folderName = item.assetFolderName
        let basePath = libraryPath.isEmpty ? assetRoot : "\(assetRoot)/\(libraryPath)"

        let candidates = [
            "\(basePath)/\(folderName)",
            "\(basePath)/\(folderName.withCurlyApostrophes)",
            "\(basePath)/\(folderName.normalizingApostrophes)"
        ]

        for path in candidates {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                return path
            }
        }
        return nil
    }

    /// Finds an existing collection folder, preferring `preferredLibrary`
    /// (from the collection kind) before the other usual places.
    static func resolveCollection(assetRoot: String, item: ResolvedItem, preferredLibrary: String?) -> String? {
        var order = collectionLibraryPaths
        if let preferredLibrary, let i = order.firstIndex(of: preferredLibrary) {
            order.remove(at: i)
            order.insert(preferredLibrary, at: 0)
        }
        for lib in order {
            if let path = resolve(assetRoot: assetRoot, libraryPath: lib, item: item) { return path }
        }
        return nil
    }

    /// Library folder for a collection when none exists yet: shows for a
    /// series collection, otherwise movies (TMDB collections are movie
    /// collections).
    static func defaultCollectionLibrary(collectionKind: String?) -> String {
        collectionKind?.lowercased() == "series" ? Constants.Media.Types.shows : Constants.Media.Types.movies
    }

    /// Folder to save into, relative to the asset root. Movies and shows use
    /// "<movies|shows>/Title (Year) {tmdb-ID}". A collection reuses its
    /// existing folder wherever it is; otherwise "<movies|shows>/<Name>".
    static func saveSubdirectory(
        assetRoot: String, item: ResolvedItem, mediaType: MediaType, collectionKind: String?
    ) -> String {
        switch mediaType {
        case .tv:
            return "\(Constants.Media.Types.shows)/\(item.assetFolderName)"
        case .movie:
            return "\(Constants.Media.Types.movies)/\(item.assetFolderName)"
        case .collection:
            let preferred = defaultCollectionLibrary(collectionKind: collectionKind)
            if let existing = resolveCollection(assetRoot: assetRoot, item: item, preferredLibrary: preferred) {
                return relative(existing, to: assetRoot)
            }
            return "\(preferred)/\(item.assetFolderName)"
        }
    }

    static func relative(_ path: String, to root: String) -> String {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }
}

// MARK: - Listing model

struct LocalAssetFile: Sendable {
    let name: String
    /// Path relative to ASSET_PATH, used to address the file in thumb/file URLs.
    let relativePath: String
    let size: Int
    /// Modification time, seconds since 1970. Used as a cache-buster.
    let modified: Int
    /// True when this is the file Update Plex would upload for its slot.
    let selected: Bool
}

struct LocalSeason: Sendable {
    let season: Int
    let posters: [LocalAssetFile]
    let episodes: [LocalEpisode]
}

struct LocalEpisode: Sendable {
    let season: Int
    let episode: Int
    let files: [LocalAssetFile]
}

struct LocalAssetListing: Sendable {
    /// "movie" or "tv": the library the folder was found in (or would be).
    let kind: String
    /// Folder relative to ASSET_PATH. The expected path when not found.
    let folder: String
    let found: Bool
    let posters: [LocalAssetFile]
    let backdrops: [LocalAssetFile]
    let logos: [LocalAssetFile]
    let squareArt: [LocalAssetFile]
    /// Only populated for shows.
    let seasons: [LocalSeason]
}

// MARK: - Service

struct LocalAssetService: Sendable {
    let assetRoot: String

    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg"]

    /// Builds the listing. `kinds` is the ordered list of libraries to try
    /// (one entry for movie/tv, both for an undisambiguated collection); the
    /// first library containing the folder wins.
    /// A collection's folder is looked for in all the usual places
    /// (AssetFolderResolver.collectionLibraryPaths), by its plain name.
    func collectionListing(item: ResolvedItem, collectionKind: String?) -> LocalAssetListing {
        let preferred = AssetFolderResolver.defaultCollectionLibrary(collectionKind: collectionKind)
        if let folder = AssetFolderResolver.resolveCollection(
            assetRoot: assetRoot, item: item, preferredLibrary: preferred
        ) {
            return build(folder: folder, kind: .collection)
        }
        return LocalAssetListing(
            kind: "collection", folder: "\(preferred)/\(item.assetFolderName)", found: false,
            posters: [], backdrops: [], logos: [], squareArt: [], seasons: []
        )
    }

    func listing(item: ResolvedItem, kinds: [MediaType]) -> LocalAssetListing {
        precondition(!kinds.isEmpty)

        for kind in kinds {
            let libPath = Self.libraryPath(for: kind)
            if let folder = AssetFolderResolver.resolve(
                assetRoot: assetRoot, libraryPath: libPath, item: item
            ) {
                return build(folder: folder, kind: kind)
            }
        }

        // Not found anywhere: report the expected location for the first kind.
        let kind = kinds[0]
        let expected = "\(Self.libraryPath(for: kind))/\(item.assetFolderName)"
        return LocalAssetListing(
            kind: kind == .tv ? "tv" : "movie", folder: expected, found: false,
            posters: [], backdrops: [], logos: [], squareArt: [], seasons: []
        )
    }

    private static func libraryPath(for kind: MediaType) -> String {
        kind == .tv ? Constants.Media.Types.shows : Constants.Media.Types.movies
    }

    // MARK: Build

    private func build(folder: String, kind: MediaType) -> LocalAssetListing {
        let scanner = AssetScanner(metadataPath: folder)
        let assets = scanner.scanAssets() // relative-to-folder -> absolute

        // What Update Plex would pick, for the `selected` flag.
        var chosen = Set<String>()
        let picks: [String?] = [
            scanner.findPoster(in: assets), scanner.findBackdrop(in: assets),
            scanner.findLogo(in: assets), scanner.findSquareArt(in: assets)
        ]
        for case let path? in picks {
            chosen.insert(path)
        }

        var posters: [LocalAssetFile] = []
        var backdrops: [LocalAssetFile] = []
        var logos: [LocalAssetFile] = []
        var squareArt: [LocalAssetFile] = []
        var seasonPosters: [Int: [LocalAssetFile]] = [:]
        var episodes: [Int: [Int: [LocalAssetFile]]] = [:] // season -> episode -> files

        let isTV = (kind == .tv)
        if isTV {
            for poster in scanner.findSeasonPosters(in: assets) {
                chosen.insert(poster.filePath)
            }
            for card in scanner.findEpisodeTitleCards(in: assets) {
                chosen.insert(card.filePath)
            }
        }

        let seasonRegex = try? NSRegularExpression(
            pattern: #"^season(\d{1,3})(?:-poster)?\.(png|jpe?g)$"#, options: .caseInsensitive)
        let episodeRegex = try? NSRegularExpression(
            pattern: #"^S(\d{1,3})E(\d{1,4})\.(png|jpe?g)$"#, options: .caseInsensitive)

        for (relative, absolute) in assets {
            let name = (relative as NSString).lastPathComponent
            let ext = (name as NSString).pathExtension.lowercased()
            guard Self.imageExtensions.contains(ext) else { continue }
            let atRoot = !relative.contains("/")
            let lower = name.lowercased()

            guard let file = makeFile(name: name, absolute: absolute,
                                      selected: chosen.contains(absolute)) else { continue }

            if isTV, let m = Self.match(episodeRegex, name), m.count == 2 {
                episodes[m[0], default: [:]][m[1], default: []].append(file)
                continue
            }
            guard atRoot else { continue }

            if isTV, let m = Self.match(seasonRegex, name), m.count == 1 {
                seasonPosters[m[0], default: []].append(file)
            } else if lower.hasPrefix("poster") {
                posters.append(file)
            } else if ["background", "backdrop", "fanart"].contains(where: { lower.hasPrefix($0) }) {
                backdrops.append(file)
            } else if lower.hasPrefix("logo") || lower.hasPrefix("clearlogo") {
                logos.append(file)
            } else if lower.hasPrefix("squareart") {
                squareArt.append(file)
            }
        }

        var seasons: [LocalSeason] = []
        if isTV {
            let seasonNumbers = Set(seasonPosters.keys).union(episodes.keys).sorted()
            for s in seasonNumbers {
                let eps = (episodes[s] ?? [:])
                    .sorted { $0.key < $1.key }
                    .map { LocalEpisode(season: s, episode: $0.key, files: Self.ordered($0.value)) }
                seasons.append(LocalSeason(
                    season: s, posters: Self.ordered(seasonPosters[s] ?? []), episodes: eps
                ))
            }
        }

        return LocalAssetListing(
            kind: isTV ? "tv" : (kind == .collection ? "collection" : "movie"),
            folder: relativeToRoot(folder),
            found: true,
            posters: Self.ordered(posters),
            backdrops: Self.ordered(backdrops),
            logos: Self.ordered(logos),
            squareArt: Self.ordered(squareArt),
            seasons: seasons
        )
    }

    // MARK: - Slots already filled (gallery "On disk" badges)

    /// One artwork slot: a kind (the Mediux kind names, which TMDB's poster,
    /// backdrop and logo share) plus its season and episode where they apply.
    struct SlotQuery: Sendable {
        let kind: String
        let season: Int?
        let episode: Int?

        /// Key into slotIndex(folder:); nil for an unknown kind or a missing
        /// season or episode number.
        var indexKey: String? {
            switch kind {
            case "poster", "backdrop", "logo", "squareArt":
                return kind
            case "seasonPoster", "seasonBackdrop":
                guard let season else { return nil }
                return "\(kind)|\(season)"
            case "titlecard":
                guard let season, let episode else { return nil }
                return "titlecard|\(season)|\(episode)"
            default:
                return nil
            }
        }
    }

    /// Every image in a title folder, filed under the slot it fills, newest
    /// first. Names are read the way Show Local and Update Plex read them, so
    /// a TMDB background.png fills the same backdrop slot as a Mediux
    /// backdrop.jpg. A folder that does not exist gives an empty index.
    func slotIndex(folder: String) -> [String: [LocalAssetFile]] {
        let assets = AssetScanner(metadataPath: folder).scanAssets()
        let seasonRegex = try? NSRegularExpression(
            pattern: #"^season(\d{1,3})(?:-poster)?\.(png|jpe?g)$"#, options: .caseInsensitive)
        let seasonBackdropRegex = try? NSRegularExpression(
            pattern: #"^season(\d{1,3})_(?:background|backdrop)\.(png|jpe?g)$"#, options: .caseInsensitive)
        let episodeRegex = try? NSRegularExpression(
            pattern: #"^S(\d{1,3})E(\d{1,4})\.(png|jpe?g)$"#, options: .caseInsensitive)

        var index: [String: [LocalAssetFile]] = [:]
        for (relative, absolute) in assets {
            let name = (relative as NSString).lastPathComponent
            let lower = name.lowercased()
            let key: String
            if let m = Self.match(episodeRegex, name), m.count == 2 {
                key = "titlecard|\(m[0])|\(m[1])"
            } else if relative.contains("/") {
                continue
            } else if let m = Self.match(seasonBackdropRegex, name), m.count == 1 {
                key = "seasonBackdrop|\(m[0])"
            } else if let m = Self.match(seasonRegex, name), m.count == 1 {
                key = "seasonPoster|\(m[0])"
            } else if lower.hasPrefix("poster") {
                key = "poster"
            } else if ["background", "backdrop", "fanart"].contains(where: { lower.hasPrefix($0) }) {
                key = "backdrop"
            } else if lower.hasPrefix("logo") || lower.hasPrefix("clearlogo") {
                key = "logo"
            } else if lower.hasPrefix("squareart") {
                key = "squareArt"
            } else {
                continue
            }
            guard let file = makeFile(name: name, absolute: absolute, selected: false) else { continue }
            index[key, default: []].append(file)
        }
        return index.mapValues { files in files.sorted { $0.modified > $1.modified } }
    }

    /// The title's existing folder, or nil. Shows and movies: under shows/
    /// or movies/, with the usual apostrophe variants. Collections: wherever
    /// the folder already is.
    func existingFolder(item: ResolvedItem, mediaType: MediaType, collectionKind: String?) -> String? {
        switch mediaType {
        case .tv:
            return AssetFolderResolver.resolve(
                assetRoot: assetRoot, libraryPath: Constants.Media.Types.shows, item: item)
        case .movie:
            return AssetFolderResolver.resolve(
                assetRoot: assetRoot, libraryPath: Constants.Media.Types.movies, item: item)
        case .collection:
            return AssetFolderResolver.resolveCollection(
                assetRoot: assetRoot, item: item,
                preferredLibrary: AssetFolderResolver.defaultCollectionLibrary(collectionKind: collectionKind))
        }
    }

    // MARK: Helpers

    /// Selected file first, then by name, so the tile that matters leads.
    private static func ordered(_ files: [LocalAssetFile]) -> [LocalAssetFile] {
        files.sorted { a, b in
            if a.selected != b.selected { return a.selected }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// Integer capture groups for a full match, or nil.
    private static func match(_ regex: NSRegularExpression?, _ name: String) -> [Int]? {
        guard let regex,
              let m = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name))
        else { return nil }
        var values: [Int] = []
        // Last group is the extension; skip it.
        for i in 1..<max(1, m.numberOfRanges - 1) {
            guard let r = Range(m.range(at: i), in: name), let v = Int(name[r]) else { return nil }
            values.append(v)
        }
        return values
    }

    private func makeFile(name: String, absolute: String, selected: Bool) -> LocalAssetFile? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: absolute) else {
            return nil
        }
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        let modified = Int((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
        return LocalAssetFile(
            name: name, relativePath: relativeToRoot(absolute),
            size: size, modified: modified, selected: selected
        )
    }

    private func relativeToRoot(_ path: String) -> String {
        let prefix = assetRoot.hasSuffix("/") ? assetRoot : assetRoot + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    // MARK: - Safe path resolution for serving files

    /// Resolves a client-supplied path relative to ASSET_PATH into an absolute
    /// path, refusing anything that escapes the root or is not an image file.
    func absolutePath(forRelative relative: String) -> String? {
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.contains("\0") else {
            return nil
        }
        let components = relative.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.contains(where: { $0 == ".." || $0 == "." }) else { return nil }

        let ext = (relative as NSString).pathExtension.lowercased()
        guard Self.imageExtensions.contains(ext) else { return nil }

        let rootURL = URL(fileURLWithPath: assetRoot).standardizedFileURL.resolvingSymlinksInPath()
        let candidate = rootURL.appendingPathComponent(relative)
            .standardizedFileURL.resolvingSymlinksInPath()

        let rootPath = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        guard candidate.path.hasPrefix(rootPath) else { return nil }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir),
              !isDir.boolValue else { return nil }
        return candidate.path
    }
}
