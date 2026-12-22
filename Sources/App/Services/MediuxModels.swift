//
//  MediuxModels.swift
//  Arya
//
//  Response types for the Mediux public API (https://api.mediux.io),
//  transcribed from the OpenAPI 3.1 document at
//  https://docs.mediux.io/openapi.json. Only the fields this app reads are
//  declared; Codable ignores the rest. Fields the spec marks required but
//  this app can do without are optional here, so a small change on Mediux's
//  side degrades one detail instead of failing the whole response.
//
//  Shapes used (all GET, no auth, no query strings):
//    /{movies|shows|collections}/tmdb/{tmdbId}   302 -> /{family}/{id}
//    /{movies|shows|collections}/{id}            TitleDetail
//    /{movies|shows|collections}/{id}/sets       [SetSummary]
//    /{movies|shows|collections}/{id}/assets     TitleAssets
//    /seasons/{id}/assets                        SeasonAssets
//    /movie-set/{id}  /show-set/{id}  /collection-set/{id}
//    /config                                     Config (reachability check)
//

import Foundation

enum MX {
    /// Every success response: the result is under `data`.
    struct Envelope<T: Decodable>: Decodable {
        let data: T
    }

    /// Every error response: `data` is null and `error` carries a stable code.
    struct ErrorEnvelope: Decodable {
        let error: ErrorBody
    }

    struct ErrorBody: Decodable {
        let code: String
        let message: String?
        let requestId: String?
    }

    // MARK: Images

    /// A community image inside a Set.
    struct AssetImage: Decodable, Sendable {
        let id: String
        let `extension`: String
        let language: String?
        let edition: String?
        let width: Int?
        let height: Int?
        let fileSize: Int?
    }

    struct Creator: Decodable, Sendable {
        let id: String?
        let username: String
    }

    struct SetRef: Decodable, Sendable {
        let kind: String
        let id: Int
    }

    /// A community image from an `/assets` route, with its Set and creator.
    struct Asset: Decodable, Sendable {
        let id: String
        let `extension`: String
        let language: String?
        let edition: String?
        let width: Int?
        let height: Int?
        let fileSize: Int?
        let set: SetRef?
        let creator: Creator?
    }

    // MARK: Titles

struct ExternalIds: Decodable, Sendable {
        let tmdb: String?
    }

    struct SeasonSummary: Decodable, Sendable {
        let id: Int
        let seasonNumber: Int
        let title: String?
        let episodes: [EpisodeSummary]?
    }

    struct EpisodeSummary: Decodable, Sendable {
        let id: Int
        let episodeNumber: Int
        let title: String?
    }

    /// `GET /movies/{id}`, `/shows/{id}` or `/collections/{id}`: the fields
    /// the three share, plus a Show's seasons.
    struct TitleDetail: Decodable, Sendable {
        let kind: String
        let id: Int
        let title: String
        let year: Int?
        let externalIds: ExternalIds?
        let seasons: [SeasonSummary]?
    }

    // MARK: Sets

    /// One entry of `GET /{family}/{id}/sets`.
    struct SetSummary: Decodable, Sendable {
        let id: Int
        let title: String
        let creator: Creator
        let language: String?
        let downloadCount: Int?
        let downloadAverage: Int?
        let createdAt: String?
        let updatedAt: String?
    }

    struct ShowSet: Decodable, Sendable {
        let id: Int
        let title: String
        let description: String?
        let creator: Creator
        let language: String?
        let downloadCount: Int?
        let updatedAt: String?
        let show: ShowSetShow
    }

    struct ShowSetShow: Decodable, Sendable {
        let id: Int
        let title: String
        let year: Int?
        let poster: AssetImage?
        let backdrop: AssetImage?
        let logo: AssetImage?
        let squareArt: AssetImage?
        let seasons: [ShowSetSeason]?
    }

    struct ShowSetSeason: Decodable, Sendable {
        let id: Int
        let seasonNumber: Int
        let poster: AssetImage?
        let backdrop: AssetImage?
        let episodes: [ShowSetEpisode]?
    }

    struct ShowSetEpisode: Decodable, Sendable {
        let id: Int
        let episodeNumber: Int
        let title: String?
        let titlecard: AssetImage?
    }

    struct MovieSet: Decodable, Sendable {
        let id: Int
        let title: String
        let description: String?
        let creator: Creator
        let language: String?
        let edition: String?
        let downloadCount: Int?
        let updatedAt: String?
        let movie: SetMovie
    }

    /// A Movie inside a Movie Set or a Collection Set.
    struct SetMovie: Decodable, Sendable {
        let id: Int
        let title: String
        let year: Int?
        let poster: AssetImage?
        let backdrop: AssetImage?
        let logo: AssetImage?
        let squareArt: AssetImage?
    }

    struct CollectionSet: Decodable, Sendable {
        let id: Int
        let title: String
        let description: String?
        let creator: Creator
        let language: String?
        let edition: String?
        let downloadCount: Int?
        let updatedAt: String?
        let collection: SetCollection
    }

    struct SetCollection: Decodable, Sendable {
        let id: Int
        let title: String
        let year: Int?
        let poster: AssetImage?
        let backdrop: AssetImage?
        let logo: AssetImage?
        let squareArt: AssetImage?
        let movies: [SetMovie]?
    }

    // MARK: Assets routes

    /// `GET /{family}/{id}/assets`. Movies and Shows also have `thumbs`,
    /// which this app does not use.
    struct TitleAssets: Decodable, Sendable {
        let posters: [Asset]?
        let backdrops: [Asset]?
        let logos: [Asset]?
        let squareArts: [Asset]?
    }

    /// `GET /seasons/{id}/assets`. `episodes` lists only Episodes that have
    /// title cards.
    struct SeasonAssets: Decodable, Sendable {
        let posters: [Asset]?
        let backdrops: [Asset]?
        let episodes: [SeasonAssetsEpisode]?
    }

    struct SeasonAssetsEpisode: Decodable, Sendable {
        let id: Int
        let episodeNumber: Int
        let titlecards: [Asset]?
    }

    // MARK: Config

    struct Config: Decodable, Sendable {
        let languages: [Language]?
        let images: ConfigImages?
    }

    struct ConfigImages: Decodable, Sendable {
        let areas: [String: ConfigArea]?
    }

    struct ConfigArea: Decodable, Sendable {
        /// Whether `/assets/jpg/{id}.jpg` copies are offered for this area.
        let jpg: Bool?
    }

    struct Language: Decodable, Sendable {
        let code: String
        let name: String
    }
}
