//
//  LibraryGridMerge.swift
//  Arya
//
//  Joins the poster grid's titles from Plex and Silo into one list.
//
//  Movies and shows are the same title when their TMDB ids match, or, when
//  either has no TMDB id, when title and year are both the same. Collections
//  match by name ("Alien" and "Alien Collection" are one). Plex leads for a
//  title on both: its poster, title, dates and HD / 4K badges are shown, and
//  Silo fills in what Plex does not have. Silo's added dates are when Silo
//  first saw the files, which for a newly set-up server says little.
//

import Foundation

enum LibraryGridMerge {
    static func merge(plex: [LibraryGridItem], silo: [LibraryGridItem], isCollection: Bool) -> [LibraryGridItem] {
        var out: [LibraryGridItem] = []
        var byId: [Int: Int] = [:]
        var byName: [String: Int] = [:]

        for item in plex + silo {
            let name = nameKey(item, isCollection: isCollection)
            if let i = match(item, name: name, in: out, byId: byId, byName: byName, isCollection: isCollection) {
                out[i] = join(out[i], item)
                if let id = out[i].tmdbId, byId[id] == nil { byId[id] = i }
            } else {
                if let id = item.tmdbId, byId[id] == nil { byId[id] = out.count }
                if let name, byName[name] == nil { byName[name] = out.count }
                out.append(item)
            }
        }
        return out
    }

    private static func match(
        _ item: LibraryGridItem, name: String?, in out: [LibraryGridItem],
        byId: [Int: Int], byName: [String: Int], isCollection: Bool
    ) -> Int? {
        // Plex's own list is already merged: its titles never join each other.
        guard item.servers == [ScanServer.silo.rawValue] else { return nil }
        if let id = item.tmdbId, let i = byId[id] { return i }
        guard let name, let i = byName[name] else { return nil }
        // Two different TMDB ids are two titles, whatever they are called.
        if !isCollection, item.tmdbId != nil, out[i].tmdbId != nil { return nil }
        return i
    }

    private static func nameKey(_ item: LibraryGridItem, isCollection: Bool) -> String? {
        if isCollection { return collectionName(item.title) }
        guard let year = item.year else { return nil }
        return "\(fold(item.title))|\(year)"
    }

    static func collectionName(_ title: String) -> String {
        let t = fold(title)
        let suffix = " collection"
        return t.hasSuffix(suffix) ? String(t.dropLast(suffix.count)) : t
    }

    private static func fold(_ s: String) -> String {
        s.normalizingApostrophes.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func join(_ a: LibraryGridItem, _ b: LibraryGridItem) -> LibraryGridItem {
        LibraryGridItem(
            id: a.id, title: a.title, sortTitle: a.sortTitle,
            year: a.year ?? b.year, tmdbId: a.tmdbId ?? b.tmdbId, thumb: a.thumb ?? b.thumb,
            libs: a.libs.isEmpty ? b.libs : a.libs, ratingKeys: a.ratingKeys,
            addedAt: a.addedAt ?? b.addedAt, released: a.released ?? b.released,
            childCount: a.childCount ?? b.childCount, lastEpisodeAt: a.lastEpisodeAt ?? b.lastEpisodeAt,
            episodeRank: a.episodeRank,
            servers: a.servers + b.servers.filter { !a.servers.contains($0) }
        )
    }
}
