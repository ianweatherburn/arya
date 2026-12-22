//
//  Constants.swift
//  Arya
//
//  Service URLs and media-library folder names.
//

import Foundation

enum Constants {
    enum Services {
        enum TMDB {
            static let baseURL = "https://api.themoviedb.org/3"
            static let imageURL = "https://image.tmdb.org/t/p"
            static let languages = ["en"]
        }
        enum Flip {
            // JPEG re-encode quality used when flipping. 0.0...1.0
            static let quality = 0.6
        }
        enum Plex {
            static let librarySection = "/library/sections"
            static let tokenParam = "X-Plex-Token"
            static let pathParam = "path"
        }
    }

    enum Media {
        enum Types {
            static let shows = "shows"
            static let movies = "movies"
            static let collections = "collections"
        }
    }
}
