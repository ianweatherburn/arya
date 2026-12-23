//
//  DTOs.swift
//  Arya
//
//  Request and response payloads for the JSON API. Kept in one file for now;
//  these are the contract the Svelte front-end (Phase 5) will code against.
//

import Vapor

// MARK: - Search

struct SearchResultDTO: Content {
    let id: Int
    let title: String
    let year: String
    /// Full release / first-air date ("YYYY-MM-DD"), or "" when TMDB has
    /// none (collections, unreleased titles). Lets the UI sort newest first
    /// within a year, which `year` alone cannot.
    let date: String
    let overview: String
    let posterPath: String?
    let backdropPath: String?
    let mediaType: String

    init(from item: TMDBMediaItem, mediaType: MediaType) {
        self.id = item.id
        self.title = item.displayTitle
        self.year = item.displayYear
        if let d = item.releaseDate, !d.isEmpty {
            self.date = d
        } else if let d = item.firstAirDate, !d.isEmpty {
            self.date = d
        } else {
            self.date = ""
        }
        self.overview = item.overview
        self.posterPath = item.posterPath
        self.backdropPath = item.backdropPath
        self.mediaType = mediaType.rawValue
    }
}

// MARK: - Image metadata

struct ImageDTO: Content {
    let filePath: String
    let width: Int
    let height: Int
    let aspectRatio: Double
    let voteAverage: Double

    init(from image: TMDBImage) {
        self.filePath = image.filePath
        self.width = image.width
        self.height = image.height
        self.aspectRatio = image.aspectRatio
        self.voteAverage = image.voteAverage
    }
}

struct ImagesResponseDTO: Content {
    let id: Int
    let posters: [ImageDTO]
    let backdrops: [ImageDTO]
    let logos: [ImageDTO]
}

// MARK: - Download

/// Where a download should land. For tv -> shows, movie -> movies. For a
/// collection, the client must disambiguate by sending collectionKind, because
/// the server cannot prompt the user mid-request.
struct DownloadRequest: Content {
    let imagePath: String          // TMDB file_path, e.g. "/abc123.jpg"
    let imageType: String          // "poster" | "backdrop" | "logo"
    let mediaType: String          // "tv" | "movie" | "collection"
    let collectionKind: String?    // "movie" | "series" (required when mediaType == collection)
    let title: String              // display title
    let year: String               // 4-digit year or ""
    let tmdbId: Int
    let flip: Bool?                 // mirror horizontally (default false)
    /// What to do if a file with this asset name already exists:
    /// "ask" (default): reply 409 with DownloadConflictResponse, save nothing;
    /// "overwrite": replace it; "duplicate": keep it and save as poster_1 etc.
    /// The overwriteExistingDownloads preference turns "ask" into "overwrite".
    let onConflict: String?
}

/// 409 body for a download that would collide with existing files.
struct DownloadConflictResponse: Content {
    let conflict: Bool
    let existing: [String]      // file names already present, e.g. ["poster.jpg"]
    let folder: String          // relative to ASSET_PATH
}

struct DownloadResponse: Content {
    let savedPath: String          // absolute path written
    let relativePath: String       // path under ASSET_PATH
    let fileName: String           // e.g. "poster.png"
    let folder: String             // e.g. "movies/The Matrix (1999) {tmdb-603}"
    /// Files removed because the save replaced them (overwrite only).
    var replaced: [String]? = nil
}

// MARK: - Plex libraries

struct PlexLibraryDTO: Content {
    let key: String
    let title: String
    let type: String

    init(from library: PlexLibrary) {
        self.key = library.key
        self.title = library.title
        self.type = library.type
    }
}

// MARK: - Plex scan / upload

/// Identifies the media item and library slot to act on. uhd controls whether
/// the 4K library is also targeted.
struct PlexScanRequest: Content {
    let tmdbId: Int
    let title: String
    let year: String
    let mediaType: String          // "tv" | "movie" | "collection"
    let collectionKind: String?    // "movie" | "series" when mediaType == collection
    let uhd: Bool
    /// Optional title / year to search Plex with instead of the TMDB ones,
    /// for when Plex's metadata disagrees (e.g. 2023 vs 2024). Only the Plex
    /// lookup uses them; the asset folder is still found from title / year.
    /// searchYear "" means search without a year.
    let searchTitle: String?
    let searchYear: String?
}

/// One candidate asset upload, returned by /scan and echoed back (selected) to
/// /upload. taskId is a stable identifier within the scan response.
struct PlexTaskDTO: Content {
    let taskId: String
    let type: String               // AssetType.rawValue
    let displayName: String
    let filePath: String           // absolute path on disk
    let ratingKey: String
    let sectionId: String
    /// 4K library task. Optional so an upload body without it still decodes.
    let isUHD: Bool?
}

struct PlexScanResponse: Content {
    let tasks: [PlexTaskDTO]
    let assetFolder: String        // resolved folder that was scanned
    let warnings: [String]         // e.g. library-not-found notes
    /// The Plex item matched in each library, e.g. "Catching Dust (2023)"
    /// or "Catching Dust (2023) · 4K", so the user can confirm it.
    var plexMatches: [String]? = nil
}

struct PlexUploadRequest: Content {
    let tasks: [PlexTaskDTO]       // the subset the user chose to upload
}

struct PlexUploadResultDTO: Content {
    let taskId: String
    let displayName: String
    let success: Bool
    let error: String?
}

struct PlexUploadResponse: Content {
    let results: [PlexUploadResultDTO]
    let overlayRemoved: Bool
    let completed: Int
    let failed: Int
}

// MARK: - Settings

struct SettingsDTO: Content {
    var showTMDBID: Bool
    var plexShowAssetPreview: Bool
    var gridSize: String
    /// "Always update 4K library": default for the Update Plex 4K checkbox.
    /// Optional on input so an older cached UI that omits it still saves.
    var alwaysUpdate4K: Bool?
    /// Optional on input so an older cached UI that omits it still saves.
    var overwriteExistingDownloads: Bool?
    /// Optional on input so an older cached UI that omits it still saves.
    var showFirstResultLocalAssets: Bool?
    /// Optional on input so an older cached UI that omits it still saves.
    var mediuxEnabled: Bool?
    /// Mediux language codes in order of preference ("xx" = textless).
    var mediuxLanguages: [String]?
    /// Artwork sources (at least one must stay on). Optional on input so an
    /// older cached UI that omits them still saves.
    var tmdbEnabled: Bool?
    var tpdbEnabled: Bool?
    var tpdbScrapeEnabled: Bool?
    var tpdbZipEnabled: Bool?
    /// Poster grid default order per type, and minutes between
    /// automatic refreshes (0 = off).
    var gridSortTV: String?
    var gridSortMovie: String?
    var gridSortCollection: String?
    var gridRefreshMinutes: Int?
    /// Plex Unavailable Manager's address ("" = no "Check files" link).
    var pumURL: String?
    /// Full library scan pauses, in seconds.
    var scanTitlePause: Double?
    var scanImagePause: Double?
    /// One "Update Servers" button instead of Update Plex + Update Silo.
    var combineServerUpdates: Bool?
    var maxHistoryItems: Int
    var maxCachedItems: Int
    var cacheMultiplier: Int
}

struct LibraryMappingDTO: Content {
    var sectionId: String
    var name: String
    var assetFolder: String

    init(from m: PlexLibraryMapping) {
        self.sectionId = m.sectionId
        self.name = m.name
        self.assetFolder = m.assetFolder
    }

    init(sectionId: String, name: String, assetFolder: String) {
        self.sectionId = sectionId
        self.name = name
        self.assetFolder = assetFolder
    }

    var model: PlexLibraryMapping {
        PlexLibraryMapping(sectionId: sectionId, name: name, assetFolder: assetFolder)
    }
}

struct LibraryMappingsDTO: Content {
    var shows: LibraryMappingDTO
    var shows4K: LibraryMappingDTO
    var movies: LibraryMappingDTO
    var movies4K: LibraryMappingDTO

    init(from m: PlexLibraryMappings) {
        self.shows = LibraryMappingDTO(from: m.shows)
        self.shows4K = LibraryMappingDTO(from: m.shows4K)
        self.movies = LibraryMappingDTO(from: m.movies)
        self.movies4K = LibraryMappingDTO(from: m.movies4K)
    }

    var model: PlexLibraryMappings {
        PlexLibraryMappings(
            shows: shows.model, shows4K: shows4K.model,
            movies: movies.model, movies4K: movies4K.model
        )
    }
}

// MARK: - History

struct HistoryItemDTO: Content {
    let id: String
    let searchText: String
    let mediaType: String
    let timestamp: Date

    init(from item: SearchHistoryItem) {
        self.id = item.id.uuidString
        self.searchText = item.searchText
        self.mediaType = item.mediaType.rawValue
        self.timestamp = item.timestamp
    }
}

// MARK: - Generic error body

struct APIError: Content {
    let error: String
}

// MARK: - Local assets (Show Local)

/// GET /api/local/assets query. For a collection, collectionKind may be
/// omitted, in which case both libraries are tried (movies first).
struct LocalAssetsQuery: Content {
    let tmdbId: Int
    let title: String
    let year: String?
    let mediaType: String
    let collectionKind: String?
}

struct LocalAssetFileDTO: Content {
    let name: String
    let path: String        // relative to ASSET_PATH
    let size: Int
    let modified: Int       // seconds since 1970, used as a cache-buster
    let selected: Bool      // the file Update Plex would upload for this slot

    init(_ f: LocalAssetFile) {
        self.name = f.name
        self.path = f.relativePath
        self.size = f.size
        self.modified = f.modified
        self.selected = f.selected
    }
}

struct LocalEpisodeDTO: Content {
    let episode: Int
    let files: [LocalAssetFileDTO]
}

struct LocalSeasonDTO: Content {
    let season: Int
    let posters: [LocalAssetFileDTO]
    let episodes: [LocalEpisodeDTO]
}

struct LocalAssetsResponse: Content {
    let kind: String        // "movie" | "tv"
    let folder: String      // relative to ASSET_PATH (expected path when not found)
    let found: Bool
    let posters: [LocalAssetFileDTO]
    let backdrops: [LocalAssetFileDTO]
    let logos: [LocalAssetFileDTO]
    let squareArt: [LocalAssetFileDTO]
    let seasons: [LocalSeasonDTO]

    init(_ l: LocalAssetListing) {
        self.kind = l.kind
        self.folder = l.folder
        self.found = l.found
        self.posters = l.posters.map(LocalAssetFileDTO.init)
        self.backdrops = l.backdrops.map(LocalAssetFileDTO.init)
        self.logos = l.logos.map(LocalAssetFileDTO.init)
        self.squareArt = l.squareArt.map(LocalAssetFileDTO.init)
        self.seasons = l.seasons.map { s in
            LocalSeasonDTO(
                season: s.season,
                posters: s.posters.map(LocalAssetFileDTO.init),
                episodes: s.episodes.map { e in
                    LocalEpisodeDTO(episode: e.episode, files: e.files.map(LocalAssetFileDTO.init))
                }
            )
        }
    }
}

// MARK: - Local delete (Show Local)

/// POST /api/local/slots: which artwork slots of a title already have a
/// file on disk (gallery "On disk" badges and "Save missing").
struct LocalSlotQueryDTO: Content {
    let kind: String            // poster, backdrop, logo, squareArt, seasonPoster, seasonBackdrop, titlecard
    let season: Int?
    let episode: Int?
    /// A film's Mediux id, for a Collection Set's film artwork (that film's folder).
    let movieMediuxId: Int?
}

struct LocalSlotsRequest: Content {
    let mediaType: String       // "tv" | "movie" | "collection"
    let tmdbId: Int
    let title: String
    let year: String?
    let collectionKind: String?
    let slots: [LocalSlotQueryDTO]
}

struct LocalSlotResultDTO: Content {
    let kind: String
    let season: Int?
    let episode: Int?
    let movieMediuxId: Int?
    /// false when the slot could not be checked (unknown kind, or a film
    /// Mediux could not resolve); files is then empty.
    let known: Bool
    /// Files filling the slot, newest first. Empty: nothing on disk.
    let files: [LocalAssetFileDTO]
}

/// Results in the order of the request's slots.
struct LocalSlotsResponse: Content {
    let slots: [LocalSlotResultDTO]
}

struct LocalDeleteRequest: Content {
    let paths: [String]     // relative to ASSET_PATH
}

struct LocalDeleteFailure: Content {
    let path: String
    let error: String
}

struct LocalDeleteResponse: Content {
    let deleted: [String]
    let failed: [LocalDeleteFailure]
}
