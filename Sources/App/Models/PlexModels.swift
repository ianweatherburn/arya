//
//  PlexModels.swift
//  Arya
//
//  Models for Plex libraries and items.
//

import Foundation

// MARK: - Plex Library

struct PlexLibrary: Codable, Identifiable, Hashable, Sendable {
    let key: String
    let title: String
    let type: String

    var id: String { key }

    enum CodingKeys: String, CodingKey {
        case key
        case title
        case type
    }
}

// MARK: - Plex Season

struct PlexSeason: Codable, Identifiable, Sendable {
    let ratingKey: String
    let index: Int
    let title: String

    var id: String { ratingKey }

    enum CodingKeys: String, CodingKey {
        case ratingKey
        case index
        case title
    }
}

// MARK: - Plex Episode

struct PlexEpisode: Codable, Identifiable, Sendable {
    let ratingKey: String
    let index: Int
    let parentIndex: Int  // Season number
    let title: String

    var id: String { ratingKey }
    var seasonNumber: Int { parentIndex }
    var episodeNumber: Int { index }

    enum CodingKeys: String, CodingKey {
        case ratingKey
        case index
        case parentIndex
        case title
    }
}

// MARK: - Children Response (Seasons / Episodes)

struct PlexChildrenResponse: Codable, Sendable {
    let mediaContainer: MediaContainer

    struct MediaContainer: Codable, Sendable {
        let metadata: [PlexMetadata]

        enum CodingKeys: String, CodingKey {
            case metadata = "Metadata"
        }
    }

    struct PlexMetadata: Codable, Sendable {
        let ratingKey: String
        let index: Int
        let parentIndex: Int?
        let title: String

        enum CodingKeys: String, CodingKey {
            case ratingKey
            case index
            case parentIndex
            case title
        }
    }

    enum CodingKeys: String, CodingKey {
        case mediaContainer = "MediaContainer"
    }
}

// MARK: - Libraries Response

struct PlexLibrariesResponse: Codable, Sendable {
    let mediaContainer: MediaContainer

    struct MediaContainer: Codable, Sendable {
        let directory: [PlexLibrary]

        enum CodingKeys: String, CodingKey {
            case directory = "Directory"
        }
    }

    enum CodingKeys: String, CodingKey {
        case mediaContainer = "MediaContainer"
    }
}
