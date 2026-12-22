//
//  TPDbService.swift
//  Arya
//
//  ThePosterDB (theposterdb.com) has no public API, so artwork is read from
//  its web pages, the way NakedRoboticCore/artwork-curator does it. Parsing
//  lives in TPDbParser (TPDbModels.swift); this file is the HTTP side.
//
//  Pages read:
//    /search?term=<title>&section=movies|shows|collections
//        result links to /posters/<mediaId>, text "Title (Year)"
//    /posters/<mediaId>?page=N
//        every poster of one title, 24 a page; movies and shows carry the
//        TMDB id ([data-media-source=tmdb][data-media-id]), collections don't
//    /set/<setId>
//        a set's posters, plus "Additional Posters" and "Additional Set - …"
//    /poster/<posterId>
//        one poster: its title's TMDB id and its set
//  Images:
//    /api/assets/<posterId>          the full-size original (JPEG)
//    images.theposterdb.com/...      the optimized thumbnail on each card
//
//  Being a good guest: pages are fetched one at a time with at least
//  `minInterval` between them, parsed results are cached for `pageTTL`, and
//  the TMDB id -> ThePosterDB title mapping is remembered on disk
//  (TPDbLinkStore), so a title is looked up once.
//
//  On Linux, FoundationNetworking crashes the server when it follows a
//  redirect itself (see MediuxService.session), so this session declines
//  redirects and get(_:) follows them with a fresh request.
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Errors

enum TPDbError: Error, CustomStringConvertible {
    /// ThePosterDB is off in Settings.
    case disabled
    /// "Read ThePosterDB's website" is off (ZIP import may still be on).
    case scrapingDisabled
    /// "Import ThePosterDB ZIP files" is off.
    case zipDisabled
    case notFound(String)
    /// Cloudflare or the site refused us (403, a challenge page, 503).
    case blocked(status: Int)
    case rateLimited
    case http(status: Int)
    case badResponse(String)

    var description: String {
        switch self {
        case .disabled:
            return "ThePosterDB is turned off. Turn on \"Enable ThePosterDB\" in Settings."
        case .scrapingDisabled:
            return "Reading ThePosterDB's website is turned off in Settings. Use ZIP import instead."
        case .zipDisabled:
            return "ThePosterDB ZIP import is turned off in Settings."
        case .notFound(let what):
            return "\(what) was not found on ThePosterDB."
        case .blocked(let status):
            return "ThePosterDB refused the request (HTTP \(status)). It may be checking for bots; try again later, or use ZIP import."
        case .rateLimited:
            return "ThePosterDB asked us to slow down. Try again in a few minutes."
        case .http(let status):
            return "ThePosterDB returned HTTP \(status)."
        case .badResponse(let detail):
            return "Unexpected response from ThePosterDB: \(detail)"
        }
    }
}

// MARK: - Service

final class TPDbService: Sendable {
    static let siteHost = "https://theposterdb.com"
    static let imageHost = "images.theposterdb.com"

    /// Browser-like headers: ThePosterDB sits behind Cloudflare, which turns
    /// away obvious scripts. Same headers artwork-curator sends.
    private static let userAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36"

    /// Settings: "Enable ThePosterDB", "Read ThePosterDB's website",
    /// "Import ThePosterDB ZIP files". Changeable at runtime.
    private let flags = TPDbFlags()
    var isEnabled: Bool { flags.enabled }
    var scrapingAllowed: Bool { flags.enabled && flags.scrape }
    var zipAllowed: Bool { flags.enabled && flags.zip }
    func setFlags(enabled: Bool, scrape: Bool, zip: Bool) {
        flags.set(enabled: enabled, scrape: scrape, zip: zip)
    }

    /// Minimum gap between two requests to ThePosterDB.
    private static let minInterval: TimeInterval = 1.0
    /// How long a parsed page is reused.
    private static let pageTTL: TimeInterval = 6 * 60 * 60
    /// A failed title lookup is retried after this long.
    private static let missTTL: TimeInterval = 6 * 60 * 60
    /// Search results checked against the TMDB id before giving up.
    private static let maxVerify = 5

    private let gate = TPDbGate(minInterval: TPDbService.minInterval)
    private let backoff = TPDbBackoff()
    private let session = URLSession(
        configuration: .ephemeral, delegate: TPDbNoRedirectDelegate(), delegateQueue: nil
    )

    private let searches = LRUCache<String, Stamped<[TPDbMediaRef]>>(capacity: 200)
    private let mediaPages = LRUCache<String, Stamped<TPDbMediaPage>>(capacity: 300)
    private let sets = LRUCache<Int, Stamped<TPDbSetDetail>>(capacity: 300)
    private let posterPages = LRUCache<Int, Stamped<TPDbPosterInfo>>(capacity: 500)
    private let thumbs = LRUCache<String, Data>(capacity: 400)
    private let misses = LRUCache<String, Date>(capacity: 500)
    let links: TPDbLinkStore

    private struct Stamped<T: Sendable>: Sendable {
        let value: T
        let at: Date
        var fresh: Bool { Date().timeIntervalSince(at) < TPDbService.pageTTL }
    }

    init(enabled: Bool, scrape: Bool, zip: Bool, linkFile: URL) {
        links = TPDbLinkStore(file: linkFile)
        flags.set(enabled: enabled, scrape: scrape, zip: zip)
    }

    static func setURL(_ id: Int) -> String { "\(siteHost)/set/\(id)" }
    static func mediaURL(_ id: Int) -> String { "\(siteHost)/posters/\(id)" }
    static func posterURL(_ id: Int) -> String { "\(siteHost)/poster/\(id)" }

    // MARK: Status

    /// Reads the home page, to show in Settings that ThePosterDB answers.
    func checkReachable() async throws {
        guard scrapingAllowed else { throw isEnabled ? TPDbError.scrapingDisabled : TPDbError.disabled }
        _ = try await getText("/")
    }

    // MARK: Finding a title

    /// The ThePosterDB title for a TMDB item: a remembered link, else a
    /// search whose results are checked against the TMDB id (movies, shows)
    /// or matched by name (collections).
    func match(_ mediaType: MediaType, tmdbId: Int, title: String, year: String) async throws -> TPDbTitleMatch {
        guard scrapingAllowed else { throw isEnabled ? TPDbError.scrapingDisabled : TPDbError.disabled }
        let section = TPDbParser.section(mediaType)
        let searchURL = "\(Self.siteHost)/search?term=\(Self.encode(title))&section=\(section)"

        if let linked = await links.get(mediaType, tmdbId: tmdbId) {
            return TPDbTitleMatch(found: true, media: linked, candidates: [], searchURL: searchURL)
        }

        let missKey = "\(mediaType.rawValue):\(tmdbId)"
        let candidates = try await search(title, section: section)
        if let at = await misses.get(missKey), Date().timeIntervalSince(at) < Self.missTTL {
            return TPDbTitleMatch(found: false, media: nil, candidates: candidates, searchURL: searchURL)
        }

        let ranked = TPDbParser.rank(candidates, title: title, year: year)

        if mediaType == .collection {
            // No TMDB id on collection pages: an exact name is the match.
            let want = TPDbParser.normalize(title)
            if let exact = ranked.first(where: { TPDbParser.normalize(TPDbParser.splitYear($0.title).name) == want }) {
                await links.set(mediaType, tmdbId: tmdbId, media: exact, verified: false)
                return TPDbTitleMatch(found: true, media: exact, candidates: candidates, searchURL: searchURL)
            }
        } else {
            for candidate in ranked.prefix(Self.maxVerify) {
                // A result that has gone is skipped; being blocked or rate
                // limited ends the lookup (and is not remembered as a miss).
                let page: TPDbMediaPage
                do {
                    page = try await mediaPage(candidate.id, page: 1)
                } catch TPDbError.notFound {
                    continue
                }
                if page.tmdbId == tmdbId {
                    let media = TPDbMediaRef(id: candidate.id, title: page.title ?? candidate.title,
                                             url: Self.mediaURL(candidate.id))
                    await links.set(mediaType, tmdbId: tmdbId, media: media, verified: true)
                    return TPDbTitleMatch(found: true, media: media, candidates: candidates, searchURL: searchURL)
                }
            }
        }
        await misses.set(missKey, value: Date())
        return TPDbTitleMatch(found: false, media: nil, candidates: candidates, searchURL: searchURL)
    }

    /// The user picked (or pasted) the ThePosterDB title for a TMDB item.
    func link(_ mediaType: MediaType, tmdbId: Int, mediaId: Int) async throws -> TPDbMediaRef {
        guard scrapingAllowed else { throw isEnabled ? TPDbError.scrapingDisabled : TPDbError.disabled }
        let page = try await mediaPage(mediaId, page: 1)
        let media = TPDbMediaRef(id: mediaId, title: page.title ?? "ThePosterDB title \(mediaId)",
                                 url: Self.mediaURL(mediaId))
        await links.set(mediaType, tmdbId: tmdbId, media: media, verified: page.tmdbId == tmdbId)
        await misses.set("\(mediaType.rawValue):\(tmdbId)", value: .distantPast)
        return media
    }

    func unlink(_ mediaType: MediaType, tmdbId: Int) async {
        await links.remove(mediaType, tmdbId: tmdbId)
        await misses.set("\(mediaType.rawValue):\(tmdbId)", value: .distantPast)
    }

    func search(_ term: String, section: String) async throws -> [TPDbMediaRef] {
        let key = "\(section):\(term.lowercased())"
        if let hit = await searches.get(key), hit.fresh { return hit.value }
        let html = try await getText("/search?term=\(Self.encode(term))&section=\(section)")
        let results = try TPDbParser.searchResults(html)
        await searches.set(key, value: Stamped(value: results, at: Date()))
        return results
    }

    // MARK: Pages

    /// One page (24 posters) of a title's posters.
    func mediaPage(_ mediaId: Int, page: Int) async throws -> TPDbMediaPage {
        guard scrapingAllowed else { throw isEnabled ? TPDbError.scrapingDisabled : TPDbError.disabled }
        let key = "\(mediaId):\(page)"
        if let hit = await mediaPages.get(key), hit.fresh { return hit.value }
        let path = page > 1 ? "/posters/\(mediaId)?page=\(page)" : "/posters/\(mediaId)"
        let html = try await getText(path, notFound: "This title")
        let parsed = try TPDbParser.mediaPage(html, mediaId: mediaId, page: page)
        await mediaPages.set(key, value: Stamped(value: parsed, at: Date()))
        return parsed
    }

    /// A set with its additional posters and links to its additional sets.
    func set(_ setId: Int) async throws -> TPDbSetDetail {
        guard scrapingAllowed else { throw isEnabled ? TPDbError.scrapingDisabled : TPDbError.disabled }
        if let hit = await sets.get(setId), hit.fresh { return hit.value }
        let html = try await getText("/set/\(setId)", notFound: "This set")
        let parsed = try TPDbParser.setPage(html, setId: setId)
        await sets.set(setId, value: Stamped(value: parsed, at: Date()))
        return parsed
    }

    /// One poster's title (with its TMDB id) and set.
    func posterInfo(_ posterId: Int) async throws -> TPDbPosterInfo {
        guard scrapingAllowed else { throw isEnabled ? TPDbError.scrapingDisabled : TPDbError.disabled }
        if let hit = await posterPages.get(posterId), hit.fresh { return hit.value }
        let html = try await getText("/poster/\(posterId)", notFound: "This poster")
        let parsed = try TPDbParser.posterPage(html, posterId: posterId)
        await posterPages.set(posterId, value: Stamped(value: parsed, at: Date()))
        return parsed
    }

    /// What a pasted ThePosterDB address points at.
    func resolve(url raw: String) async throws -> TPDbURLTarget {
        guard scrapingAllowed else { throw isEnabled ? TPDbError.scrapingDisabled : TPDbError.disabled }
        guard let target = TPDbParser.urlTarget(raw) else {
            throw TPDbError.badResponse("not a ThePosterDB set, poster or title address")
        }
        guard target.type == "poster", let posterId = target.posterId else { return target }
        let info = try await posterInfo(posterId)
        guard let setId = info.setId else { throw TPDbError.notFound("This poster's set") }
        return TPDbURLTarget(type: "set", setId: setId, mediaId: nil, posterId: posterId, tmdbId: info.tmdbId)
    }

    // MARK: Images

    /// The full-size original of a poster.
    func original(posterId: Int) async throws -> Data {
        guard isEnabled else { throw TPDbError.disabled }
        guard scrapingAllowed else { throw TPDbError.scrapingDisabled }
        var (data, response) = try await send(path: "/api/assets/\(posterId)", accept: "image/*", timeout: 120)
        // The session declines redirects (see the header note); follow one
        // to ThePosterDB's own hosts by hand.
        if (301...308).contains(response.statusCode), let location = Self.header("Location", in: response),
           let url = URL(string: location, relativeTo: URL(string: Self.siteHost))?.absoluteURL,
           url.scheme == "https", let host = url.host, host.hasSuffix("theposterdb.com") {
            (data, response) = try await transport(URLRequest(url: url, timeoutInterval: 120), accept: "image/*")
        }
        guard response.statusCode == 200 else { throw Self.error(for: response.statusCode, body: data, what: "This poster") }
        guard !data.isEmpty, Self.looksLikeImage(data) else { throw TPDbError.badResponse("the poster is not an image") }
        return data
    }

    /// A card's optimized thumbnail, for browsers that can't load it from
    /// images.theposterdb.com directly. Only that host is fetched.
    func thumbnail(url raw: String) async throws -> Data {
        guard scrapingAllowed else { throw isEnabled ? TPDbError.scrapingDisabled : TPDbError.disabled }
        guard let url = URL(string: raw), url.scheme == "https", url.host == Self.imageHost else {
            throw TPDbError.badResponse("not a ThePosterDB thumbnail")
        }
        if let hit = await thumbs.get(raw) { return hit }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("\(Self.siteHost)/", forHTTPHeaderField: "Referer")
        let (data, response) = try await transport(request, accept: "image/*")
        guard response.statusCode == 200, Self.looksLikeImage(data) else {
            throw Self.error(for: response.statusCode, body: data, what: "This thumbnail")
        }
        await thumbs.set(raw, value: data)
        return data
    }

    // MARK: Transport

    private func getText(_ path: String, notFound: String = "This page", redirectsLeft: Int = 3) async throws -> String {
        let (data, response) = try await send(path: path, accept: "text/html,application/xhtml+xml", timeout: 30)
        switch response.statusCode {
        case 200:
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                throw TPDbError.badResponse("unreadable page")
            }
            if TPDbParser.isChallenge(text) { throw TPDbError.blocked(status: 200) }
            return text
        case 301, 302, 303, 307, 308:
            guard redirectsLeft > 0, let location = Self.header("Location", in: response),
                  let next = Self.sitePath(location) else {
                throw TPDbError.badResponse("unexpected redirect from \(path)")
            }
            if next.hasPrefix("/login") { throw TPDbError.blocked(status: response.statusCode) }
            return try await getText(next, notFound: notFound, redirectsLeft: redirectsLeft - 1)
        default:
            throw Self.error(for: response.statusCode, body: data, what: notFound)
        }
    }

    private func send(path: String, accept: String, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: Self.siteHost + path) else { throw TPDbError.badResponse("bad path \(path)") }
        return try await transport(URLRequest(url: url, timeoutInterval: timeout), accept: accept)
    }

    /// One request through the politeness gate. 429 pauses ThePosterDB
    /// calls for a few minutes.
    private func transport(_ original: URLRequest, accept: String) async throws -> (Data, HTTPURLResponse) {
        if await backoff.isPaused() { throw TPDbError.rateLimited }
        var request = original
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("?0", forHTTPHeaderField: "Sec-Ch-Ua-Mobile")
        request.setValue("\"Windows\"", forHTTPHeaderField: "Sec-Ch-Ua-Platform")

        await gate.wait()
        let (data, response) = try await session.asyncData(for: request)
        guard let http = response as? HTTPURLResponse else { throw TPDbError.badResponse("no HTTP response") }
        if http.statusCode == 429 {
            let wait = Self.header("Retry-After", in: http).flatMap { TimeInterval($0) } ?? 300
            await backoff.pause(for: wait)
            throw TPDbError.rateLimited
        }
        return (data, http)
    }

    private static func error(for status: Int, body: Data, what: String) -> TPDbError {
        switch status {
        case 404, 410: return .notFound(what)
        case 403, 503: return .blocked(status: status)
        case 429: return .rateLimited
        default: return .http(status: status)
        }
    }

    /// "/path?query" for an address on theposterdb.com, else nil.
    private static func sitePath(_ location: String) -> String? {
        if location.hasPrefix("/") { return location }
        guard let url = URL(string: location), let host = url.host,
              host == "theposterdb.com" || host == "www.theposterdb.com" else { return nil }
        var path = url.path.isEmpty ? "/" : url.path
        if let q = url.query { path += "?\(q)" }
        return path
    }

    private static func header(_ name: String, in response: HTTPURLResponse) -> String? {
        for (key, value) in response.allHeaderFields {
            if let k = key as? String, k.caseInsensitiveCompare(name) == .orderedSame { return value as? String }
        }
        return nil
    }

    static func encode(_ s: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// JPEG, PNG or WebP magic bytes.
    static func looksLikeImage(_ data: Data) -> Bool {
        let b = [UInt8](data.prefix(12))
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return true }
        if b.count >= 4, b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return true }
        if b.count >= 12, b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46,
           b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 { return true }
        return false
    }
}

// MARK: - Remembered links (TMDB id -> ThePosterDB title)

/// tpdb-links.json next to config.json: which ThePosterDB title belongs to
/// a TMDB item, verified by TMDB id or picked by the user. Kept so a title
/// is looked up on ThePosterDB once, not on every visit.
actor TPDbLinkStore {
    struct Entry: Codable, Sendable {
        let mediaId: Int
        let title: String
        /// true when ThePosterDB's page carried the same TMDB id.
        let verified: Bool
    }

    private let file: URL
    private var entries: [String: Entry]

    init(file: URL) {
        self.file = file
        if let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = decoded
        } else {
            entries = [:]
        }
    }

    private func key(_ t: MediaType, _ id: Int) -> String { "\(t.rawValue):\(id)" }

    func get(_ t: MediaType, tmdbId: Int) -> TPDbMediaRef? {
        guard let e = entries[key(t, tmdbId)] else { return nil }
        return TPDbMediaRef(id: e.mediaId, title: e.title, url: TPDbService.mediaURL(e.mediaId))
    }

    func set(_ t: MediaType, tmdbId: Int, media: TPDbMediaRef, verified: Bool) {
        entries[key(t, tmdbId)] = Entry(mediaId: media.id, title: media.title, verified: verified)
        save()
    }

    func remove(_ t: MediaType, tmdbId: Int) {
        entries[key(t, tmdbId)] = nil
        save()
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: file, options: .atomic)
    }
}

// MARK: - Helpers

/// Spaces requests at least `minInterval` apart, in arrival order.
private actor TPDbGate {
    private let minInterval: TimeInterval
    private var next = Date.distantPast

    init(minInterval: TimeInterval) { self.minInterval = minInterval }

    func wait() async {
        let now = Date()
        let slot = max(now, next)
        next = slot.addingTimeInterval(minInterval)
        let delay = slot.timeIntervalSince(now)
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
    }
}

private actor TPDbBackoff {
    private var until: Date?

    func isPaused() -> Bool {
        guard let until else { return false }
        if until <= Date() { self.until = nil; return false }
        return true
    }

    func pause(for seconds: TimeInterval) {
        let date = Date().addingTimeInterval(min(max(seconds, 30), 3600))
        if let current = until, current > date { return }
        until = date
    }
}

private final class TPDbFlags: @unchecked Sendable {
    private let lock = NSLock()
    private var _enabled = true, _scrape = true, _zip = true

    var enabled: Bool { lock.lock(); defer { lock.unlock() }; return _enabled }
    var scrape: Bool { lock.lock(); defer { lock.unlock() }; return _scrape }
    var zip: Bool { lock.lock(); defer { lock.unlock() }; return _zip }

    func set(enabled: Bool, scrape: Bool, zip: Bool) {
        lock.lock(); defer { lock.unlock() }
        _enabled = enabled; _scrape = scrape; _zip = zip
    }
}

private final class TPDbNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @Sendable @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
