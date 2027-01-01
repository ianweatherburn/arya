//
//  SiloTitleMatch.swift
//  Arya
//
//  Finds a title in Silo's catalog by name and year, for titles that Silo
//  does not tie to the same TMDB id. Plex does this lookup itself; Silo's rows
//  are compared here, ignoring case, accents and punctuation ("&" is "and").
//

import Foundation

enum SiloTitleMatch {
    enum Outcome {
        case match(SiloService.CatalogItem)
        /// Nothing fits; names of titles that come close.
        case none([String])
        /// More than one fits and nothing tells them apart.
        case several([String])
    }

    private static let maxNames = 5

    /// A title the user typed. An exact name wins; otherwise a name that
    /// contains it, if there is only one. `year` "" means any year.
    static func find(title: String, year: String, tmdbId: Int, in rows: [SiloService.CatalogItem]) -> Outcome {
        let wanted = key(title)
        let wantedYear = Int(year)
        let named = rows.map { (row: $0, key: key($0.title ?? "")) }
        let exact = named.filter { $0.key == wanted }.map { $0.row }
        // One or two letters are inside almost every title.
        let partial = wanted.count < 3 ? [] : named.filter { $0.key != wanted && $0.key.contains(wanted) }.map { $0.row }

        for group in [exact, partial] {
            let fits = group.filter { year.isEmpty || $0.year == wantedYear }
            if fits.count == 1 { return .match(fits[0]) }
            if fits.count > 1 {
                if let same = fits.first(where: { $0.tmdbId == String(tmdbId) }) { return .match(same) }
                return .several(names(fits))
            }
        }
        return .none(names(exact + partial))
    }

    /// The only title without a TMDB id that has exactly this name and year.
    static func unidentified(title: String, year: String, in rows: [SiloService.CatalogItem]) -> SiloService.CatalogItem? {
        guard let year = Int(year) else { return nil }
        let wanted = key(title)
        let fits = rows.filter { ($0.tmdbId ?? "").isEmpty && $0.year == year && key($0.title ?? "") == wanted }
        return fits.count == 1 ? fits[0] : nil
    }

    private static func names(_ rows: [SiloService.CatalogItem]) -> [String] {
        rows.prefix(maxNames).map { $0.displayName }
    }

    static func key(_ title: String) -> String {
        let plain = title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased()
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "\u{2019}", with: "")
            .replacingOccurrences(of: "'", with: "")
        let words = plain.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        // A title made only of symbols is compared as it is.
        return words.isEmpty ? plain.trimmingCharacters(in: .whitespaces) : words.joined(separator: " ")
    }
}
