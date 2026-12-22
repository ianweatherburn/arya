//
//  TPDbModels.swift
//  Arya
//
//  ThePosterDB response types (JSON shared with the frontend) and the HTML
//  parser that produces them. ThePosterDB has no API, so everything here
//  depends on its page markup. The selectors match the site as checked in
//  December 2026 and the ones artwork-curator relies on:
//
//    poster card     div.col-6.col-lg-2.p-1
//                      div.overlay[data-poster-id][data-poster-type]
//                      p.text-break            "Title (Year) - Season 2"
//                      p.uploaded-by a         uploader
//                      a[href*=/set/]          the poster's set
//                      source[type=image/jpeg] optimized thumbnail
//                    (a card holding a.view_all is a "view all" link, not a poster)
//    title / poster  [data-media-source=tmdb][data-media-id]  TMDB id
//    set page        p#set-title a, then div.mt-4 sections whose label
//                    (p span) is "Additional Posters" or "Additional Set - …"
//    search          main div.row a[href*=/posters/]   "Title (Year)"
//
//  When ThePosterDB changes its markup, this file is the one to fix.
//

import Foundation
import SwiftSoup

// MARK: - Shared types

/// What a ThePosterDB poster becomes on disk.
enum TPDbAssetKind: String, Codable, Sendable {
    /// poster.jpg: a movie poster, show cover or collection poster.
    case poster
    /// SeasonNN.jpg in the show folder (Season00 = Specials).
    case seasonPoster
}

/// A ThePosterDB title ("/posters/<id>").
struct TPDbMediaRef: Codable, Sendable {
    let id: Int
    let title: String
    let url: String
}

struct TPDbTitleMatch: Codable, Sendable {
    /// false when no search result could be tied to the TMDB item.
    let found: Bool
    let media: TPDbMediaRef?
    /// Search results, so the user can pick when nothing matched.
    let candidates: [TPDbMediaRef]
    let searchURL: String
}

struct TPDbPoster: Codable, Sendable {
    let id: Int
    /// "movie" | "show" | "collection" | "other"
    let type: String
    /// The card text, e.g. "Breaking Bad (2008) - Season 1".
    let title: String
    /// The title part, e.g. "Breaking Bad (2008)".
    let baseTitle: String
    let name: String
    let year: Int?
    /// nil for a title poster; 0 = Specials.
    let season: Int?
    let kind: TPDbAssetKind
    let uploader: String?
    let setId: Int?
    let thumbnail: String?
}

struct TPDbMediaPage: Codable, Sendable {
    let mediaId: Int
    let title: String?
    /// The TMDB id ThePosterDB has for this title (movies and shows).
    let tmdbId: Int?
    let page: Int
    let hasMore: Bool
    let posters: [TPDbPoster]
}

struct TPDbSetRef: Codable, Sendable {
    let id: Int
    let title: String
    let url: String
}

struct TPDbSetDetail: Codable, Sendable {
    let id: Int
    let title: String
    let author: String?
    let url: String
    let posters: [TPDbPoster]
    /// The set's "Additional Posters" section.
    let additionalPosters: [TPDbPoster]
    /// "Additional Set - …" sections; each loads as a set of its own.
    let additionalSets: [TPDbSetRef]
}

struct TPDbPosterInfo: Codable, Sendable {
    let posterId: Int
    let title: String?
    let tmdbId: Int?
    let mediaType: String?
    let setId: Int?
}

/// What a pasted ThePosterDB address points at.
struct TPDbURLTarget: Codable, Sendable {
    /// "set" | "media"
    let type: String
    let setId: Int?
    let mediaId: Int?
    /// Set when the address was a single poster.
    let posterId: Int?
    let tmdbId: Int?
}

// MARK: - Parser

enum TPDbParser {
    static func section(_ mediaType: MediaType) -> String {
        switch mediaType {
        case .tv: return "shows"
        case .movie: return "movies"
        case .collection: return "collections"
        }
    }

    /// Cloudflare's "checking your browser" page instead of the real one.
    static func isChallenge(_ html: String) -> Bool {
        let head = html.prefix(6000)
        return head.contains("<title>Just a moment")
            || head.contains("cf-browser-verification")
            || head.contains("Attention Required! | Cloudflare")
    }

    // MARK: Pages

    static func searchResults(_ html: String) throws -> [TPDbMediaRef] {
        let doc = try parse(html)
        var seen = Set<Int>()
        var out: [TPDbMediaRef] = []
        for a in try doc.select("main div.row a[href*=/posters/]").array() {
            guard let id = trailingId(try a.attr("href"), after: "/posters/"), !seen.contains(id) else { continue }
            let text = clean(try a.text())
            guard !text.isEmpty else { continue }
            seen.insert(id)
            out.append(TPDbMediaRef(id: id, title: text, url: TPDbService.mediaURL(id)))
        }
        return out
    }

    static func mediaPage(_ html: String, mediaId: Int, page: Int) throws -> TPDbMediaPage {
        let doc = try parse(html)
        let (tmdbId, _) = try tmdbRef(doc)
        let pages = try doc.select(".pagination a[href]").array().compactMap { a -> Int? in
            guard let href = try? a.attr("href") else { return nil }
            return queryInt(href, "page")
        }
        return TPDbMediaPage(
            mediaId: mediaId,
            title: try heading(doc),
            tmdbId: tmdbId,
            page: page,
            hasMore: pages.contains { $0 > page },
            posters: try cards(in: doc.select("main div.col-6.col-lg-2.p-1"))
        )
    }

    static func setPage(_ html: String, setId: Int) throws -> TPDbSetDetail {
        let doc = try parse(html)
        var title = ""
        if let a = try doc.select("p#set-title a").first() { title = clean(try a.text()) }
        if title.isEmpty, let p = try doc.select("p#set-title").first() { title = clean(p.ownText()) }
        if title.isEmpty { title = (try heading(doc)) ?? "Set \(setId)" }
        let author = try doc.select("main p.uploaded-by a").first().map { clean(try $0.text()) }

        guard let mainGrid = try doc.select("main div.row.d-flex.flex-wrap.m-0.w-100.mx-n1.mt-n1").first() else {
            throw TPDbError.badResponse("set \(setId) has no poster grid (has the page changed?)")
        }
        let posters = try cards(in: mainGrid.select("div.col-6.col-lg-2.p-1"))

        var additionalPosters: [TPDbPoster] = []
        var additionalSets: [TPDbSetRef] = []
        var seenSets = Set<Int>([setId])
        for section in try doc.select("main div.mt-4").array() {
            guard let label = try section.select("p span").first().map({ clean(try $0.text()) }) else { continue }
            if label == "Additional Posters" {
                let found = try cards(in: section.select("div.col-6.col-lg-2.p-1"))
                let known = Set(additionalPosters.map(\.id))
                additionalPosters += found.filter { !known.contains($0.id) }
            } else if label.hasPrefix("Additional Set") {
                let link = try section.select("a.view_all").first() ?? section.select("a[href*=/set/]").first()
                guard let href = try link?.attr("href"), let id = trailingId(href, after: "/set/"),
                      !seenSets.contains(id) else { continue }
                seenSets.insert(id)
                var name = label
                if let dash = name.range(of: "-") { name = clean(String(name[dash.upperBound...])) }
                additionalSets.append(TPDbSetRef(id: id, title: name, url: TPDbService.setURL(id)))
            }
        }
        let mainIds = Set(posters.map(\.id))
        return TPDbSetDetail(
            id: setId, title: title, author: author, url: TPDbService.setURL(setId),
            posters: posters,
            additionalPosters: additionalPosters.filter { !mainIds.contains($0.id) },
            additionalSets: additionalSets
        )
    }

    static func posterPage(_ html: String, posterId: Int) throws -> TPDbPosterInfo {
        let doc = try parse(html)
        let (tmdbId, type) = try tmdbRef(doc)
        var setId: Int?
        for a in try doc.select("a[title]").array() where try a.attr("title") == "View Set Page" {
            setId = trailingId(try a.attr("href"), after: "/set/")
            break
        }
        return TPDbPosterInfo(posterId: posterId, title: try heading(doc), tmdbId: tmdbId, mediaType: type, setId: setId)
    }

    // MARK: Cards

    private static func cards(in elements: Elements) throws -> [TPDbPoster] {
        var out: [TPDbPoster] = []
        var seen = Set<Int>()
        for card in elements.array() {
            if try !card.select("a.view_all").isEmpty() { continue }
            guard let overlay = try card.select("div.overlay[data-poster-id]").first(),
                  let id = Int(try overlay.attr("data-poster-id")), !seen.contains(id) else { continue }
            seen.insert(id)

            var type = try overlay.attr("data-poster-type").lowercased()
            if type.isEmpty, let icon = try card.select("a.text-white[title]").first() {
                type = try icon.attr("title").lowercased()
            }
            let text = clean(try card.select("p.text-break").first()?.text() ?? "")
            let parsed = parseTitle(text)
            let kindType = normalizedType(type)
            let setHref = try card.select("a[href*=/set/]").first()?.attr("href")
            let thumb = try card.select("source[type=image/jpeg]").first()?.attr("srcset")
                ?? card.select("source[srcset]").first()?.attr("srcset")

            out.append(TPDbPoster(
                id: id,
                type: kindType,
                title: text,
                baseTitle: parsed.base,
                name: parsed.name,
                year: parsed.year,
                season: kindType == "show" ? parsed.season : nil,
                kind: (kindType == "show" && parsed.season != nil) ? .seasonPoster : .poster,
                uploader: try card.select("p.uploaded-by a").first().map { clean(try $0.text()) },
                setId: setHref.flatMap { trailingId($0, after: "/set/") },
                thumbnail: thumb.flatMap { firstURL($0) }
            ))
        }
        return out
    }

    /// ThePosterDB's poster types; people, companies and categories are
    /// collection-like groupings (TPDB_COLLECTION_MEDIA_TYPES in artwork-curator).
    private static func normalizedType(_ raw: String) -> String {
        switch raw {
        case "movie": return "movie"
        case "show", "tv": return "show"
        case "collection", "person", "company", "category": return "collection"
        default: return "other"
        }
    }

    // MARK: Titles

    struct ParsedTitle: Sendable {
        let base: String
        let name: String
        let year: Int?
        let season: Int?
    }

    /// "Breaking Bad (2008) - Season 1" -> Breaking Bad, 2008, season 1.
    /// "- Specials" is season 0. A " - " that is not a season suffix stays
    /// part of the name ("Mission: Impossible - Dead Reckoning (2023)").
    static func parseTitle(_ text: String) -> ParsedTitle {
        var base = text
        var season: Int?
        if let dash = text.range(of: " - ", options: .backwards) {
            let suffix = clean(String(text[dash.upperBound...]))
            if suffix.caseInsensitiveCompare("Specials") == .orderedSame {
                season = 0
            } else if suffix.lowercased().hasPrefix("season "),
                      let n = Int(suffix.dropFirst("season ".count).trimmingCharacters(in: .whitespaces)) {
                season = n
            }
            if season != nil { base = clean(String(text[..<dash.lowerBound])) }
        }
        let (name, year) = splitYear(base)
        return ParsedTitle(base: base, name: name, year: year, season: season)
    }

    /// "Dune (2021)" -> ("Dune", 2021); "Dune Collection" -> ("Dune Collection", nil).
    static func splitYear(_ s: String) -> (name: String, year: Int?) {
        let t = clean(s)
        guard t.hasSuffix(")"), let open = t.range(of: " (", options: .backwards) else { return (t, nil) }
        let inner = t[open.upperBound..<t.index(before: t.endIndex)]
        guard inner.count == 4, let y = Int(inner) else { return (t, nil) }
        return (clean(String(t[..<open.lowerBound])), y)
    }

    /// For comparing names: lower case, no accents or punctuation, "&" = "and".
    static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: " and ")
        let kept = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// Search results most likely to be the TMDB item first: same name and
    /// year, same name, same year, then the rest in ThePosterDB's order.
    static func rank(_ candidates: [TPDbMediaRef], title: String, year: String) -> [TPDbMediaRef] {
        let want = normalize(title)
        let wantYear = Int(year.prefix(4))
        func score(_ c: TPDbMediaRef) -> Int {
            let (name, y) = splitYear(c.title)
            let n = normalize(name)
            var s = 0
            if n == want { s += 4 } else if n.hasPrefix(want) || want.hasPrefix(n) { s += 1 }
            if let wantYear, let y { s += (y == wantYear) ? 2 : (abs(y - wantYear) == 1 ? 1 : 0) }
            return s
        }
        return candidates.enumerated()
            .sorted { a, b in
                let sa = score(a.element), sb = score(b.element)
                return sa != sb ? sa > sb : a.offset < b.offset
            }
            .map(\.element)
    }

    // MARK: Addresses

    /// A ThePosterDB set, title or poster address.
    static func urlTarget(_ raw: String) -> TPDbURLTarget? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), let host = url.host?.lowercased(),
              host == "theposterdb.com" || host == "www.theposterdb.com" else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 2, let id = Int(parts[1]), id > 0 else { return nil }
        switch parts[0] {
        case "set": return TPDbURLTarget(type: "set", setId: id, mediaId: nil, posterId: nil, tmdbId: nil)
        case "posters": return TPDbURLTarget(type: "media", setId: nil, mediaId: id, posterId: nil, tmdbId: nil)
        case "poster": return TPDbURLTarget(type: "poster", setId: nil, mediaId: nil, posterId: id, tmdbId: nil)
        default: return nil
        }
    }

    // MARK: Helpers

    private static func parse(_ html: String) throws -> Document {
        do {
            return try SwiftSoup.parse(html, TPDbService.siteHost)
        } catch {
            throw TPDbError.badResponse("could not read the page: \(error)")
        }
    }

    /// The TMDB id and type ThePosterDB has for the page's title.
    private static func tmdbRef(_ doc: Document) throws -> (Int?, String?) {
        guard let el = try doc.select("[data-media-source=tmdb][data-media-id]").first()
                ?? doc.select("[data-media-id]").first() else { return (nil, nil) }
        let type = try el.attr("data-media-type")
        return (Int(try el.attr("data-media-id")), type.isEmpty ? nil : type)
    }

    private static func heading(_ doc: Document) throws -> String? {
        if let h = try doc.select("main p.h1, main h1").first() {
            let t = clean(try h.text())
            if !t.isEmpty { return t }
        }
        let title = clean(try doc.title())
        if let bar = title.range(of: " | ") { return clean(String(title[..<bar.lowerBound])) }
        return title.isEmpty ? nil : title
    }

    static func trailingId(_ href: String, after marker: String) -> Int? {
        guard let r = href.range(of: marker) else { return nil }
        let digits = href[r.upperBound...].prefix { $0.isNumber }
        return Int(digits)
    }

    private static func queryInt(_ href: String, _ name: String) -> Int? {
        guard let comps = URLComponents(string: href) else { return nil }
        return comps.queryItems?.first(where: { $0.name == name })?.value.flatMap { Int($0) }
    }

    /// The first URL in a srcset ("url 1x, url2 2x" -> url).
    private static func firstURL(_ srcset: String) -> String? {
        let first = srcset.split(separator: ",").first.map(String.init) ?? srcset
        let url = first.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init)
        guard let url, url.hasPrefix("https://") else { return nil }
        return url
    }

    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{00A0}", with: " ")
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
