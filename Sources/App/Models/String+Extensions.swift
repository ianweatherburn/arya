//
//  String+Extensions.swift
//  Arya
//
//  The apostrophe / slash / colon folder-name variants used when matching a
//  TMDB title against an on-disk asset folder.
//

import Foundation

extension String {
    var replacingColonsWithDashes: String {
        replacingOccurrences(of: ":", with: " -")
    }

    /// Convert a title to a filesystem-safe name:
    /// - Colons (:) become space-dash ( -)
    /// - Forward slashes (/) become dash (-)
    /// - Back slashes (\) become dash (-)
    /// - Curly apostrophes become straight apostrophes
    var toFileSystemSafe: String {
        replacingOccurrences(of: ":", with: " -")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .normalizingApostrophes
    }

    /// Convert all apostrophe variants to ASCII straight apostrophe (U+0027)
    var normalizingApostrophes: String {
        replacingOccurrences(of: "\u{2019}", with: "\u{0027}")
            .replacingOccurrences(of: "\u{2018}", with: "\u{0027}")
            .replacingOccurrences(of: "\u{02BC}", with: "\u{0027}")
    }

    /// Convert ASCII apostrophes to curly right apostrophe (U+2019)
    var withCurlyApostrophes: String {
        replacingOccurrences(of: "\u{0027}", with: "\u{2019}")
    }

    /// Percent-encoded form safe to interpolate into a URL query-parameter
    /// *value*.
    ///
    /// `CharacterSet.urlQueryAllowed` is the set of characters legal anywhere
    /// in a query *string*, so it deliberately leaves the sub-delimiters
    /// `& = + ; , $ ' ( ) * ! : @ / ?` unescaped. Interpolating a value
    /// encoded that way breaks the parameter apart: a title such as
    /// "Lockwood & Co." becomes `title=Lockwood%20&%20Co.`, which the server
    /// reads as `title=Lockwood ` plus a second, empty parameter. This uses
    /// the RFC 3986 unreserved set only, so every delimiter is escaped.
    var percentEncodedQueryValue: String {
        addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? self
    }
}

extension CharacterSet {
    /// RFC 3986 "unreserved" characters: the only ones that may appear
    /// unescaped inside a single URL query-parameter value.
    static let urlQueryValueAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )
}
