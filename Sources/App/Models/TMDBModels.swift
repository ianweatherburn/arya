//
//  TMDBModels.swift
//  Arya
//
//  Models for TMDB search results and images.
//

import Foundation

// MARK: - Media Type

enum MediaType: String, CaseIterable, Codable, Sendable {
    case tv
    case movie
    case collection
}

// MARK: - Search Result Item

struct TMDBMediaItem: Codable, Identifiable, Equatable, Sendable {
    let id: Int
    let title: String?
    let name: String?            // TV shows use 'name' instead of 'title'
    let overview: String
    let posterPath: String?
    let backdropPath: String?
    let releaseDate: String?
    let firstAirDate: String?    // TV shows use 'first_air_date'

    enum CodingKeys: String, CodingKey {
        case id, title, name, overview
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
        case releaseDate = "release_date"
        case firstAirDate = "first_air_date"
    }

    // Computed properties for unified access
    var displayTitle: String {
        title ?? name ?? "Unknown Title"
    }

    var displayYear: String {
        let dateString = releaseDate ?? firstAirDate ?? ""
        if dateString.count >= 4 {
            return String(dateString.prefix(4))
        }
        return ""
    }

    var formattedTitle: String {
        let year = displayYear.isEmpty ? "" : " (\(displayYear))"
        return "\(displayTitle)\(year)"
    }

    var plexTitle: String {
        let year = displayYear.isEmpty ? "" : " (\(displayYear))"
        return "\(displayTitle)\(year) {tmdb-\(id)}"
    }
}

// MARK: - Image Type

enum ImageType: String, Codable, Sendable {
    case backdrop
    case logo
    case poster
}

// MARK: - Images Response

struct TMDBImagesResponse: Codable, Sendable {
    let id: Int
    let posters: [TMDBImage]
    let backdrops: [TMDBImage]
    let logos: [TMDBImage]

    enum CodingKeys: String, CodingKey {
        case id, posters, backdrops, logos
    }

    init(id: Int, posters: [TMDBImage], backdrops: [TMDBImage], logos: [TMDBImage]) {
        self.id = id
        self.posters = posters
        self.backdrops = backdrops
        self.logos = logos
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        posters = try container.decodeIfPresent([TMDBImage].self, forKey: .posters) ?? []
        backdrops = try container.decodeIfPresent([TMDBImage].self, forKey: .backdrops) ?? []
        logos = try container.decodeIfPresent([TMDBImage].self, forKey: .logos) ?? []
    }
}

struct TMDBImage: Codable, Identifiable, Sendable {
    let aspectRatio: Double
    let height: Int
    let width: Int
    let filePath: String
    let voteAverage: Double
    let voteCount: Int

    enum CodingKeys: String, CodingKey {
        case height, width
        case aspectRatio = "aspect_ratio"
        case filePath = "file_path"
        case voteAverage = "vote_average"
        case voteCount = "vote_count"
    }

    var id: String { filePath }
}

// MARK: - Search Response

struct TMDBSearchResponse: Codable, Sendable {
    let page: Int
    let results: [TMDBMediaItem]
    let totalPages: Int
    let totalResults: Int

    enum CodingKeys: String, CodingKey {
        case page, results
        case totalPages = "total_pages"
        case totalResults = "total_results"
    }
}
