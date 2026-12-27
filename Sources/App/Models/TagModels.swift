//
//  TagModels.swift
//  Arya
//
//  Genres, collections and labels of a movie or show, as the tag editor
//  reads and changes them.
//

import Vapor

/// The raw value is Plex's name for the field.
enum TagKind: String, CaseIterable, Sendable {
    case genre, collection, label
}

struct TagSet: Content, Sendable {
    var genres: [String] = []
    var collections: [String] = []
    var labels: [String] = []

    subscript(kind: TagKind) -> [String] {
        get {
            switch kind {
            case .genre: return genres
            case .collection: return collections
            case .label: return labels
            }
        }
        set {
            switch kind {
            case .genre: genres = newValue
            case .collection: collections = newValue
            case .label: labels = newValue
            }
        }
    }

    var isEmpty: Bool { genres.isEmpty && collections.isEmpty && labels.isEmpty }

    /// What makes two tags the same: Plex capitalises labels and Silo stores
    /// them in lower case, so case and spacing do not count.
    static func key(_ tag: String) -> String {
        clean(tag).normalizingApostrophes.lowercased()
    }

    static func clean(_ tag: String) -> String {
        tag.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Without empty names and repeats, in the order given.
    static func unique(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        return tags.map(clean).filter { !$0.isEmpty && seen.insert(key($0)).inserted }
    }

    /// Every list without empty names and repeats.
    var cleaned: TagSet {
        TagSet(genres: Self.unique(genres), collections: Self.unique(collections), labels: Self.unique(labels))
    }
}

/// What adding and removing some tags does to an item's list.
struct TagChange: Sendable {
    /// Not on the item yet.
    let added: [String]
    /// On the item now, spelled as the server has them.
    let removed: [String]
    /// The complete list afterwards.
    let result: [String]

    init(current: [String], add: [String], remove: [String]) {
        let have = Set(current.map(TagSet.key))
        let drop = Set(remove.map(TagSet.key))
        added = add.filter { !have.contains(TagSet.key($0)) }
        removed = current.filter { drop.contains(TagSet.key($0)) }
        result = current.filter { !drop.contains(TagSet.key($0)) } + added
    }

    var isEmpty: Bool { added.isEmpty && removed.isEmpty }
}
