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
        enum Images {
            /// JPEG quality (1...100) whenever a saved image has to be
            /// re-encoded: flipped, or converted to .jpg. An image saved as
            /// it is keeps its original bytes.
            static let jpegQuality = 85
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
