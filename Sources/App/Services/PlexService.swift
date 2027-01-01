//
//  PlexService.swift
//  Arya
//
//  Plex API client: fetch libraries, search for a media item (with
//  apostrophe/colon/slash/ampersand title variants), upload
//  poster/backdrop/logo/square-art, remove the "Overlay" label, edit
//  genres/collections/labels, fetch seasons/episodes, refresh metadata.
//
//  Tokens are masked in log lines. Every request carries an explicit
//  timeoutInterval (see Timeout below).
//

import Foundation
import Logging
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Plex refused a write. Carries the status so a full library scan can tell
/// "busy, wait" (429 / 503) from "this image was refused".
struct PlexHTTPError: LocalizedError, Sendable {
    let status: Int
    let action: String
    var errorDescription: String? { "Plex returned HTTP \(status) for the \(action)." }
}

final class PlexService: Sendable {
    private let logger: Logger

    /// Every request carries an explicit deadline.
    ///
    /// swift-corelibs-foundation does not reliably apply a default timeout on
    /// Linux, particularly to requests carrying an `httpBody`. Without one a
    /// stalled socket blocks forever, and because `/api/plex/upload` runs its
    /// tasks sequentially inside a single HTTP request, one stalled socket
    /// hangs the whole batch with no error and no partial result. Per-request
    /// `timeoutInterval` is the lever both Darwin and corelibs honour, so it is
    /// set on every request rather than relying on session configuration
    /// (which cannot be changed on `URLSession.shared` in any case).
    private enum Timeout {
        /// Small JSON/XML reads: libraries, search, seasons, episodes, metadata.
        static let metadata: TimeInterval = 30
        /// Label edit PUTs. No body, but Plex can be slow under load.
        static let mutation: TimeInterval = 30
        /// Image POSTs. Plex processes the image before responding and the
        /// bodies are larger, so these get more room.
        static let upload: TimeInterval = 60
    }

    init(logger: Logger) {
        self.logger = logger
    }

    private func debug(_ message: @autoclosure () -> String) {
        logger.debug("\(message())")
    }

    private func normalizedServerURL(_ server: String) -> String {
        if !server.hasPrefix("http://") && !server.hasPrefix("https://") {
            return "http://\(server)"
        }
        return server
    }

    // MARK: - Fetch Libraries

    func fetchLibraries(server: String, token: String) async throws -> [PlexLibrary] {
        guard !server.isEmpty, !token.isEmpty else {
            throw URLError(.badURL)
        }

        let serverURL = normalizedServerURL(server)
        let urlString = "\(serverURL)\(Constants.Services.Plex.librarySection)?X-Plex-Token=\(token)"

        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = Timeout.metadata
        request.addValue("application/json", forHTTPHeaderField: "Accept")

        let (data, _) = try await URLSession.shared.asyncData(for: request)
        let response = try JSONDecoder().decode(PlexLibrariesResponse.self, from: data)
        return response.mediaContainer.directory
    }

    // MARK: - Upload Poster

    func uploadPoster(server: String, token: String, ratingKey: String, posterPath: String) async throws {
        guard !server.isEmpty, !token.isEmpty, !ratingKey.isEmpty, !posterPath.isEmpty else {
            throw URLError(.badURL)
        }

        let serverURL = normalizedServerURL(server)

        guard let posterData = try? Data(contentsOf: URL(fileURLWithPath: posterPath)) else {
            debug("ERROR: Failed to read poster file at \(posterPath)")
            throw URLError(.fileDoesNotExist)
        }

        let urlString = "\(serverURL)/library/metadata/\(ratingKey)/posters?X-Plex-Token=\(token)"
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = posterData
        request.timeoutInterval = Timeout.upload
        request.setValue(Self.imageMimeType(posterData, path: posterPath), forHTTPHeaderField: "Content-Type")

        let (_, response) = try await URLSession.shared.asyncData(for: request)
        try Self.validate(response, action: "poster upload")
        debug("Poster upload successful for ratingKey \(ratingKey)")
    }

    // MARK: - Upload Backdrop / Art

    func uploadBackdrop(server: String, token: String, ratingKey: String, backdropPath: String) async throws {
        guard !server.isEmpty, !token.isEmpty, !ratingKey.isEmpty, !backdropPath.isEmpty else {
            throw URLError(.badURL)
        }

        let serverURL = normalizedServerURL(server)

        guard let backdropData = try? Data(contentsOf: URL(fileURLWithPath: backdropPath)) else {
            throw URLError(.fileDoesNotExist)
        }

        let mimeType = Self.imageMimeType(backdropData, path: backdropPath)

        let urlString = "\(serverURL)/library/metadata/\(ratingKey)/arts?X-Plex-Token=\(token)"
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = backdropData
        request.timeoutInterval = Timeout.upload
        request.setValue(mimeType, forHTTPHeaderField: "Content-Type")

        let (_, response) = try await URLSession.shared.asyncData(for: request)
        try Self.validate(response, action: "backdrop upload")
        debug("Backdrop upload successful for ratingKey \(ratingKey)")
    }

    // MARK: - Upload Logo / Square Art

    func uploadLogo(server: String, token: String, ratingKey: String, logoPath: String) async throws {
        try await uploadBinaryArt(
            server: server, token: token, ratingKey: ratingKey,
            filePath: logoPath, element: "clearLogos", assetLabel: "Logo"
        )
    }

    func uploadSquareArt(server: String, token: String, ratingKey: String, squareArtPath: String) async throws {
        try await uploadBinaryArt(
            server: server, token: token, ratingKey: ratingKey,
            filePath: squareArtPath, element: "squareArts", assetLabel: "Square Art"
        )
    }

    private func uploadBinaryArt(
        server: String, token: String, ratingKey: String,
        filePath: String, element: String, assetLabel: String
    ) async throws {
        guard !server.isEmpty, !token.isEmpty, !ratingKey.isEmpty, !filePath.isEmpty else {
            throw URLError(.badURL)
        }

        let serverURL = normalizedServerURL(server)

        guard let fileData = try? Data(contentsOf: URL(fileURLWithPath: filePath)) else {
            throw URLError(.fileDoesNotExist)
        }

        let urlString = "\(serverURL)/library/metadata/\(ratingKey)/\(element)?X-Plex-Token=\(token)"
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }

        let mimeType = Self.imageMimeType(fileData, path: filePath)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = fileData
        request.timeoutInterval = Timeout.upload
        request.setValue(mimeType, forHTTPHeaderField: "Content-Type")

        let (_, response) = try await URLSession.shared.asyncData(for: request)
        try Self.validate(response, action: "\(assetLabel) upload")
        debug("\(assetLabel) upload successful for ratingKey \(ratingKey)")
    }

    // MARK: - Remove Overlay Label

    func removeOverlayLabelIfPresent(
        server: String, token: String, sectionId: String, ratingKey: String
    ) async throws -> Bool {
        guard !server.isEmpty, !token.isEmpty, !sectionId.isEmpty, !ratingKey.isEmpty else {
            throw URLError(.badURL)
        }

        let serverURL = normalizedServerURL(server)

        let metadataURLString = "\(serverURL)/library/metadata/\(ratingKey)?X-Plex-Token=\(token)"
        guard let metadataURL = URL(string: metadataURLString) else {
            throw URLError(.badURL)
        }

        var metadataRequest = URLRequest(url: metadataURL)
        metadataRequest.timeoutInterval = Timeout.metadata
        metadataRequest.addValue("application/xml", forHTTPHeaderField: "Accept")
        let (metadataData, metadataResponse) = try await URLSession.shared.asyncData(for: metadataRequest)

        guard let metaHTTP = metadataResponse as? HTTPURLResponse,
              (200...299).contains(metaHTTP.statusCode) else {
            throw URLError(.badServerResponse)
        }

        let metadataXML = String(decoding: metadataData, as: UTF8.self)
        let labelTags = parseLabelTags(from: metadataXML)
        let overlayLabels = labelTags.filter { $0.caseInsensitiveCompare("Overlay") == .orderedSame }
        let typeRaw = parseMetadataType(from: metadataXML)

        guard !overlayLabels.isEmpty else {
            return false
        }

        guard let typeRaw, let typeValue = plexTypeValue(forRawType: typeRaw) else {
            throw URLError(.cannotParseResponse)
        }

        var components = URLComponents(string: "\(serverURL)/library/sections/\(sectionId)/all")
        components?.queryItems = [
            URLQueryItem(name: "id", value: ratingKey),
            URLQueryItem(name: "type", value: String(typeValue)),
            URLQueryItem(name: "label.locked", value: "1"),
            URLQueryItem(name: "label[].tag.tag-", value: "Overlay"),
            URLQueryItem(name: "X-Plex-Token", value: token)
        ]

        guard let updateURL = components?.url else {
            throw URLError(.badURL)
        }

        var updateRequest = URLRequest(url: updateURL)
        updateRequest.httpMethod = "PUT"
        updateRequest.timeoutInterval = Timeout.mutation
        let (_, updateResponse) = try await URLSession.shared.asyncData(for: updateRequest)
        try Self.validate(updateResponse, action: "overlay label removal")
        debug("Removed 'Overlay' label for ratingKey \(ratingKey)")
        return true
    }

    // MARK: - Search for Media Item

    /// The item a lookup settled on in one library section.
    struct SearchMatch: Sendable {
        let ratingKey: String
        /// Other items in the same section whose files carry the same
        /// {tmdb-ID}, e.g. a copy Plex keeps after the file was replaced
        /// (until the library's trash is emptied).
        let otherRatingKeys: [String]
        /// How many of those others have no file on disk any more.
        let othersMissingFiles: Int
    }

    func searchMedia(
        server: String, token: String, sectionId: String,
        title: String, year: String?, tmdbId: String?, searchType: MediaType? = nil
    ) async throws -> SearchMatch? {
        guard !server.isEmpty, !token.isEmpty, !sectionId.isEmpty else {
            throw URLError(.badURL)
        }

        var titlesToTry: [(description: String, title: String)] = [("Original", title)]

        if title.contains("\u{2019}") {
            titlesToTry.append(("Straight apostrophe",
                                title.replacingOccurrences(of: "\u{2019}", with: "\u{0027}")))
        }
        if title.contains("\u{0027}") {
            titlesToTry.append(("Curly apostrophe",
                                title.replacingOccurrences(of: "\u{0027}", with: "\u{2019}")))
        }
        if title.contains(" - ") {
            titlesToTry.append(("Colon from dash",
                                title.replacingOccurrences(of: " - ", with: ": ")))
        }
        if title.contains("-") {
            titlesToTry.append(("Forward slash from dash",
                                title.replacingOccurrences(of: "-", with: "/")))
            titlesToTry.append(("Back slash from dash",
                                title.replacingOccurrences(of: "-", with: "\\")))
        }
        // Plex and TMDB disagree on "&" vs "and" often enough to be worth a
        // fallback pass in both directions.
        if title.contains("&") {
            titlesToTry.append(("\"and\" from ampersand",
                                title.replacingOccurrences(of: " & ", with: " and ")
                                     .replacingOccurrences(of: "&", with: "and")))
        }
        if title.range(of: " and ", options: .caseInsensitive) != nil {
            titlesToTry.append(("Ampersand from \"and\"",
                                title.replacingOccurrences(of: " and ", with: " & ",
                                                           options: .caseInsensitive)))
        }

        for (description, variantTitle) in titlesToTry {
            if variantTitle != title || description == "Original" {
                if let result = try await performSearch(
                    server: server, token: token, sectionId: sectionId,
                    title: variantTitle, year: year, tmdbId: tmdbId, searchType: searchType
                ) {
                    return result
                }
            }
        }
        return nil
    }

    private func performSearch(
        server: String, token: String, sectionId: String,
        title: String, year: String?, tmdbId: String?, searchType: MediaType?
    ) async throws -> SearchMatch? {
        let serverURL = normalizedServerURL(server)

        // NB: must be .percentEncodedQueryValue, not .urlQueryAllowed, which
        // leaves "&" (and "+", "=", ";") unescaped and splits the parameter.
        let encodedTitle = title.percentEncodedQueryValue

        var urlString = "\(serverURL)/library/sections/\(sectionId)/all?title=\(encodedTitle)"
        if let year, !year.isEmpty {
            urlString += "&year=\(year)"
        }
        if let searchType {
            urlString += "&type=\(plexTypeValue(for: searchType))"
        }
        urlString += "&X-Plex-Token=\(token)"

        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = Timeout.metadata
        request.addValue("application/json", forHTTPHeaderField: "Accept")
        let (data, _) = try await URLSession.shared.asyncData(for: request)

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let mediaContainer = json["MediaContainer"] as? [String: Any],
           let metadata = mediaContainer["Metadata"] as? [[String: Any]] {

            if let tmdbId {
                let tag = "{tmdb-\(tmdbId)}"
                let matches = metadata.filter { item in
                    Self.partFiles(of: item).contains { $0.contains(tag) }
                }
                if !matches.isEmpty {
                    return try await pickAvailable(matches, server: server, token: token)
                }
            }

            if let firstItem = metadata.first,
               let ratingKey = Self.ratingKey(of: firstItem) {
                return SearchMatch(ratingKey: ratingKey, otherRatingKeys: [], othersMissingFiles: 0)
            }
        }
        return nil
    }

    /// Chooses among items that all match the title's TMDB id. With one
    /// match there is nothing to choose. With several, Plex has usually kept
    /// an old item whose file was replaced: prefer the item whose files are
    /// on disk (asked with checkFiles=1), newest first; if none can be
    /// checked, the newest item.
    private func pickAvailable(
        _ matches: [[String: Any]], server: String, token: String
    ) async throws -> SearchMatch? {
        let keyed = matches.compactMap { item -> (key: String, addedAt: Int)? in
            guard let key = Self.ratingKey(of: item) else { return nil }
            return (key, Self.int(item["addedAt"]) ?? 0)
        }.sorted { $0.addedAt > $1.addedAt }

        guard let newest = keyed.first else { return nil }
        if keyed.count == 1 {
            return SearchMatch(ratingKey: newest.key, otherRatingKeys: [], othersMissingFiles: 0)
        }

        var available: [String] = []
        var missing: [String] = []
        for candidate in keyed {
            switch await filesExist(server: server, token: token, ratingKey: candidate.key) {
            case true?: available.append(candidate.key)
            case false?: missing.append(candidate.key)
            case nil: break
            }
        }

        let chosen = available.first ?? newest.key
        let allKeys = keyed.map { $0.key }
        let others = allKeys.filter { $0 != chosen }
        debug("Plex has \(keyed.count) items for one TMDB id (\(allKeys.joined(separator: ", "))); using \(chosen)")
        return SearchMatch(
            ratingKey: chosen,
            otherRatingKeys: others,
            othersMissingFiles: missing.filter { $0 != chosen }.count
        )
    }

    /// true when any of the item's files is on disk, false when none is,
    /// nil when Plex did not say.
    private func filesExist(server: String, token: String, ratingKey: String) async -> Bool? {
        let serverURL = normalizedServerURL(server)
        guard let url = URL(string: "\(serverURL)/library/metadata/\(ratingKey)?checkFiles=1&X-Plex-Token=\(token)") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = Timeout.metadata
        request.addValue("application/json", forHTTPHeaderField: "Accept")
        guard let result = try? await URLSession.shared.asyncData(for: request),
              let json = try? JSONSerialization.jsonObject(with: result.0) as? [String: Any],
              let container = json["MediaContainer"] as? [String: Any],
              let item = (container["Metadata"] as? [[String: Any]])?.first else {
            return nil
        }
        var sawFlag = false
        for media in item["Media"] as? [[String: Any]] ?? [] {
            for part in media["Part"] as? [[String: Any]] ?? [] {
                guard let exists = Self.bool(part["exists"]) else { continue }
                sawFlag = true
                if exists { return true }
            }
        }
        return sawFlag ? false : nil
    }

    private static func partFiles(of item: [String: Any]) -> [String] {
        var files: [String] = []
        for media in item["Media"] as? [[String: Any]] ?? [] {
            for part in media["Part"] as? [[String: Any]] ?? [] {
                if let file = part["file"] as? String { files.append(file) }
            }
        }
        return files
    }

    /// Plex's JSON gives ratingKey as a string, but be tolerant of a number.
    private static func ratingKey(of item: [String: Any]) -> String? {
        if let s = item["ratingKey"] as? String, !s.isEmpty { return s }
        if let n = item["ratingKey"] as? Int { return String(n) }
        return nil
    }

    private static func int(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let s = value as? String { return Int(s) }
        return nil
    }

    /// Plex writes these flags as true/false or as 1/0.
    private static func bool(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? Int { return n != 0 }
        if let s = value as? String { return s == "1" || s.lowercased() == "true" }
        return nil
    }

    // MARK: - Collections

    /// Finds a Plex collection (type 18) in a library section by name. Only
    /// an exact (case- and apostrophe-insensitive) title match counts:
    /// uploading artwork to the wrong collection is worse than not finding
    /// one. Tries the name as given, then with / without a trailing
    /// " Collection", since TMDB ("The Lord of the Rings Collection") and
    /// Kometa or Plex naming do not always agree.
    func searchCollection(
        server: String, token: String, sectionId: String, name: String
    ) async throws -> String? {
        guard !server.isEmpty, !token.isEmpty, !sectionId.isEmpty else {
            throw URLError(.badURL)
        }
        let suffix = " Collection"
        var names = [name]
        if name.hasSuffix(suffix) {
            names.append(String(name.dropLast(suffix.count)))
        } else {
            names.append(name + suffix)
        }

        func normalise(_ s: String) -> String {
            s.normalizingApostrophes.lowercased().trimmingCharacters(in: .whitespaces)
        }

        let serverURL = normalizedServerURL(server)
        for candidate in names {
            let urlString = "\(serverURL)/library/sections/\(sectionId)/all?type=18" +
                "&title=\(candidate.percentEncodedQueryValue)&X-Plex-Token=\(token)"
            guard let url = URL(string: urlString) else { throw URLError(.badURL) }

            var request = URLRequest(url: url)
            request.timeoutInterval = Timeout.metadata
            request.addValue("application/json", forHTTPHeaderField: "Accept")
            let (data, _) = try await URLSession.shared.asyncData(for: request)

            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let container = json["MediaContainer"] as? [String: Any],
                  let metadata = container["Metadata"] as? [[String: Any]] else { continue }

            let wanted = normalise(candidate)
            for item in metadata {
                if let title = item["title"] as? String, normalise(title) == wanted,
                   let ratingKey = item["ratingKey"] as? String {
                    debug("Found collection '\(title)' (ratingKey \(ratingKey)) in section \(sectionId)")
                    return ratingKey
                }
            }
        }
        return nil
    }

    // MARK: - Tags (genres, collections, labels)

    /// A movie or show with the tags the tag editor changes.
    struct TagItem: Sendable {
        let ratingKey: String
        let sectionId: String
        let typeValue: Int
        let title: String
        let year: Int?
        /// Plex's own TMDB match, if it has one.
        let tmdbId: String?
        let tags: TagSet

        var displayName: String {
            guard let year, !title.hasSuffix("(\(year))") else { return title }
            return "\(title) (\(year))"
        }
    }

    /// The item Plex itself ties to a TMDB id, among titles containing `title`.
    /// Needed for shows above all: their rows list no files, so searchMedia
    /// cannot check the {tmdb-ID} and takes the first title that fits.
    func findByTmdbGuid(
        server: String, token: String, sectionId: String, title: String, tmdbId: Int, type: MediaType
    ) async throws -> String? {
        let rows = try await metadataRows(
            server: server, token: token, path: "/library/sections/\(sectionId)/all",
            query: [("type", String(plexTypeValue(for: type))), ("title", title), ("includeGuids", "1")])
        return rows.first { Self.tmdbGuid(of: $0) == String(tmdbId) }.flatMap(Self.ratingKey(of:))
    }

    /// The one title with exactly this name. Plex's own title filter also
    /// accepts longer names: "Bang" finds "Big Bang Story". `year` "" = any.
    func findByExactTitle(
        server: String, token: String, sectionId: String, title: String, year: String, type: MediaType
    ) async throws -> String? {
        var query = [("type", String(plexTypeValue(for: type))), ("title", title)]
        if !year.isEmpty { query.append(("year", year)) }
        let rows = try await metadataRows(
            server: server, token: token, path: "/library/sections/\(sectionId)/all", query: query)
        let exact = rows.filter { TagSet.key($0["title"] as? String ?? "") == TagSet.key(title) }
        return exact.count == 1 ? Self.ratingKey(of: exact[0]) : nil
    }

    func tagItem(server: String, token: String, ratingKey: String) async throws -> TagItem? {
        guard let item = try await metadataRows(
            server: server, token: token, path: "/library/metadata/\(ratingKey)", query: []).first,
              let title = item["title"] as? String,
              let type = item["type"] as? String, let typeValue = plexTypeValue(forRawType: type),
              let section = Self.int(item["librarySectionID"]) else { return nil }
        func names(_ key: String) -> [String] {
            (item[key] as? [[String: Any]] ?? []).compactMap { $0["tag"] as? String }
        }
        return TagItem(
            ratingKey: ratingKey, sectionId: String(section), typeValue: typeValue, title: title,
            year: Self.int(item["year"]), tmdbId: Self.tmdbGuid(of: item),
            tags: TagSet(genres: names("Genre"), collections: names("Collection"), labels: names("Label")))
    }

    /// Writes the item's complete new list for each kind of tag that changes,
    /// and names the removed ones, as Plex Web does. Each changed field is
    /// locked so a metadata refresh keeps the edit. Plex creates a collection
    /// that does not exist yet.
    func editTags(server: String, token: String, item: TagItem, add: TagSet, remove: TagSet) async throws {
        var query: [(String, String)] = []
        for kind in TagKind.allCases {
            let change = TagChange(current: item.tags[kind], add: add[kind], remove: remove[kind])
            guard !change.isEmpty else { continue }
            let field = kind.rawValue
            query.append(("\(field).locked", "1"))
            for (i, tag) in change.result.enumerated() { query.append(("\(field)[\(i)].tag.tag", tag)) }
            if !change.removed.isEmpty {
                // A comma-separated list, so each name is encoded on its own first.
                query.append(("\(field)[].tag.tag-",
                              change.removed.map(\.percentEncodedQueryValue).joined(separator: ",")))
            }
        }
        guard !query.isEmpty else { return }
        let url = try tagURL(server: server, token: token, path: "/library/sections/\(item.sectionId)/all",
                             query: [("type", String(item.typeValue)), ("id", item.ratingKey)] + query)
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.timeoutInterval = Timeout.mutation
        let (_, response) = try await URLSession.shared.asyncData(for: request)
        try Self.validate(response, action: "tag update")
        debug("Updated tags of ratingKey \(item.ratingKey)")
    }

    /// The tags in use in a library section, for suggestions.
    func tagsInUse(server: String, token: String, sectionId: String, type: MediaType) async -> TagSet {
        let section = "/library/sections/\(sectionId)"
        let typeQuery = [("type", String(plexTypeValue(for: type)))]
        async let genres = try? metadataRows(server: server, token: token, path: "\(section)/genre", query: typeQuery)
        async let labels = try? metadataRows(server: server, token: token, path: "\(section)/label", query: typeQuery)
        async let collections = try? metadataRows(server: server, token: token, path: "\(section)/collections", query: [])
        func titles(_ rows: [[String: Any]]?) -> [String] {
            // A title cannot be put into a smart collection.
            (rows ?? []).filter { Self.bool($0["smart"]) != true }.compactMap { $0["title"] as? String }
        }
        return TagSet(genres: titles(await genres), collections: titles(await collections), labels: titles(await labels))
    }

    private func tagURL(server: String, token: String, path: String, query: [(String, String)]) throws -> URL {
        var base = normalizedServerURL(server)
        while base.hasSuffix("/") { base.removeLast() }
        let pairs = (query + [("X-Plex-Token", token)]).map {
            "\($0.0.percentEncodedQueryValue)=\($0.1.percentEncodedQueryValue)"
        }
        guard let url = URL(string: base + path + "?" + pairs.joined(separator: "&")) else { throw URLError(.badURL) }
        return url
    }

    /// The Metadata or Directory rows of a Plex answer.
    private func metadataRows(
        server: String, token: String, path: String, query: [(String, String)]
    ) async throws -> [[String: Any]] {
        var request = URLRequest(url: try tagURL(server: server, token: token, path: path, query: query))
        request.timeoutInterval = Timeout.metadata
        request.addValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.asyncData(for: request)
        try Self.validate(response, action: "tag lookup")
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let container = json["MediaContainer"] as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        return (container["Metadata"] ?? container["Directory"]) as? [[String: Any]] ?? []
    }

    private static func tmdbGuid(of item: [String: Any]) -> String? {
        let ids = (item["Guid"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        return ids.first { $0.hasPrefix("tmdb://") }.map { String($0.dropFirst("tmdb://".count)) }
    }

    // MARK: - Item details

    /// "Title (Year)" for a library item, used to show the user which Plex
    /// item a scan matched.
    func itemDisplayName(server: String, token: String, ratingKey: String) async throws -> String? {
        guard !server.isEmpty, !token.isEmpty, !ratingKey.isEmpty else {
            throw URLError(.badURL)
        }
        let serverURL = normalizedServerURL(server)
        let urlString = "\(serverURL)/library/metadata/\(ratingKey)?X-Plex-Token=\(token)"
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }

        var request = URLRequest(url: url)
        request.timeoutInterval = Timeout.metadata
        request.addValue("application/json", forHTTPHeaderField: "Accept")
        let (data, _) = try await URLSession.shared.asyncData(for: request)

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let container = json["MediaContainer"] as? [String: Any],
              let first = (container["Metadata"] as? [[String: Any]])?.first,
              let title = first["title"] as? String
        else { return nil }
        // Some Plex titles already carry the year ("Homicide (2024)").
        if let year = first["year"] as? Int, !title.hasSuffix("(\(year))") {
            return "\(title) (\(year))"
        }
        return title
    }

    // MARK: - Seasons / Episodes

    func getSeasons(server: String, token: String, showRatingKey: String) async throws -> [PlexSeason] {
        guard !server.isEmpty, !token.isEmpty, !showRatingKey.isEmpty else {
            throw URLError(.badURL)
        }
        let serverURL = normalizedServerURL(server)
        let urlString = "\(serverURL)/library/metadata/\(showRatingKey)/children?X-Plex-Token=\(token)"
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }

        var request = URLRequest(url: url)
        request.timeoutInterval = Timeout.metadata
        request.addValue("application/json", forHTTPHeaderField: "Accept")
        let (data, _) = try await URLSession.shared.asyncData(for: request)

        let response = try JSONDecoder().decode(PlexChildrenResponse.self, from: data)
        return response.mediaContainer.metadata.map {
            PlexSeason(ratingKey: $0.ratingKey, index: $0.index, title: $0.title)
        }
    }

    func getEpisodes(server: String, token: String, seasonRatingKey: String) async throws -> [PlexEpisode] {
        guard !server.isEmpty, !token.isEmpty, !seasonRatingKey.isEmpty else {
            throw URLError(.badURL)
        }
        let serverURL = normalizedServerURL(server)
        let urlString = "\(serverURL)/library/metadata/\(seasonRatingKey)/children?X-Plex-Token=\(token)"
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }

        var request = URLRequest(url: url)
        request.timeoutInterval = Timeout.metadata
        request.addValue("application/json", forHTTPHeaderField: "Accept")
        let (data, _) = try await URLSession.shared.asyncData(for: request)

        let response = try JSONDecoder().decode(PlexChildrenResponse.self, from: data)
        return response.mediaContainer.metadata.compactMap { metadata in
            guard let parentIndex = metadata.parentIndex else { return nil }
            return PlexEpisode(
                ratingKey: metadata.ratingKey,
                index: metadata.index,
                parentIndex: parentIndex,
                title: metadata.title
            )
        }
    }

    // MARK: - Helpers

    /// Content-Type for an artwork upload, from the file's own bytes (PNG,
    /// JPEG or WebP signature), falling back to its extension. Posters used
    /// to be sent as image/jpeg whatever the file was; PNG posters then got
    /// a 200 from Plex but did not change (PMS 1.43.6).
    static func imageMimeType(_ data: Data, path: String) -> String {
        let head = [UInt8](data.prefix(12))
        if head.count >= 8, head[0..<8].elementsEqual([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            return "image/png"
        }
        if head.count >= 3, head[0] == 0xFF, head[1] == 0xD8, head[2] == 0xFF {
            return "image/jpeg"
        }
        if head.count >= 12, head[0..<4].elementsEqual([0x52, 0x49, 0x46, 0x46]),
           head[8..<12].elementsEqual([0x57, 0x45, 0x42, 0x50]) {
            return "image/webp"
        }
        switch (path as NSString).pathExtension.lowercased() {
        case "png": return "image/png"
        case "webp": return "image/webp"
        default: return "image/jpeg"
        }
    }

    private static func validate(_ response: URLResponse, action: String) throws {
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw URLError(.userAuthenticationRequired)
            }
            throw PlexHTTPError(status: http.statusCode, action: action)
        }
    }

    private func parseLabelTags(from xml: String) -> [String] {
        let pattern = #"<Label[^>]*tag="([^"]+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(xml.startIndex..<xml.endIndex, in: xml)
        return regex.matches(in: xml, range: range).compactMap { match in
            guard match.numberOfRanges > 1,
                  let tagRange = Range(match.range(at: 1), in: xml) else { return nil }
            return String(xml[tagRange])
        }
    }

    private func parseMetadataType(from xml: String) -> String? {
        let pattern = #"<(?:Video|Directory|Photo|Track)[^>]*type="([^"]+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(xml.startIndex..<xml.endIndex, in: xml)
        guard let match = regex.firstMatch(in: xml, range: range),
              match.numberOfRanges > 1,
              let typeRange = Range(match.range(at: 1), in: xml) else { return nil }
        return String(xml[typeRange])
    }

    private func plexTypeValue(forRawType type: String) -> Int? {
        switch type {
        case "movie": return 1
        case "show": return 2
        case "season": return 3
        case "episode": return 4
        case "collection": return 18
        default: return nil
        }
    }

    private func plexTypeValue(for mediaType: MediaType) -> Int {
        switch mediaType {
        case .movie: return 1
        case .tv: return 2
        case .collection: return 18
        }
    }
}
