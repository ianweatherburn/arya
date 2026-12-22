//
//  MediuxService.swift
//  Arya
//
//  Client for the Mediux public API. Follows the Mediux Agent Skill
//  (docs.mediux.io/skills/mediux/SKILL.md):
//
//  - Requests: https://api.mediux.io, GET only, no account, key or token, no
//    query strings. Response types are in MediuxModels.swift.
//  - Caching: every JSON response's ETag is kept and sent back as
//    If-None-Match; a 304 reuses the stored copy. Nothing polls.
//  - Load: at most `maxConcurrent` requests at once. On 429 the client waits
//    for Retry-After (or backs off for 10 minutes when it is absent); on 503
//    it waits for Retry-After and tries once more.
//  - Errors branch on the HTTP status, then on `error.code`.
//  - Images: responses carry `{ id, extension }`; saving fetches the
//    original from https://img.mediux.io/assets/original/{id}.{extension}.
//    Thumbnails are loaded by the browser straight from img.mediux.io.
//
//  Titles are found by TMDB id through /{family}/tmdb/{id}, which redirects
//  to the Mediux id. The mapping is remembered for a day (Mediux stores the
//  redirect that long), a miss for an hour.
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - App-facing model

/// What a saved image becomes on disk. The raw values are part of the
/// JSON API shared with the frontend.
enum MediuxAssetKind: String, Codable, Sendable, CaseIterable {
    case poster
    case backdrop
    case logo
    case squareArt
    case seasonPoster
    case seasonBackdrop
    case titlecard
}

enum MediuxFamily: String, Sendable {
    case movie = "movies"
    case show = "shows"
    case collection = "collections"

    init(_ mediaType: MediaType) {
        switch mediaType {
        case .tv: self = .show
        case .movie: self = .movie
        case .collection: self = .collection
        }
    }

    /// Path segment of this family's Set route: /show-set/{id} and so on.
    var setRoute: String {
        switch self {
        case .movie: return "movie-set"
        case .show: return "show-set"
        case .collection: return "collection-set"
        }
    }
}

/// A film inside a Collection Set, whose artwork is saved to that film's
/// own folder.
struct MediuxMovieRef: Codable, Sendable {
    let mediuxId: Int
    let title: String
    let year: Int?
}

/// One saveable image.
struct MediuxArtwork: Codable, Sendable {
    let id: String
    let ext: String
    let kind: MediuxAssetKind
    let season: Int?
    let episode: Int?
    let episodeTitle: String?
    let language: String?
    let edition: String?
    let width: Int?
    let height: Int?
    let fileSize: Int?
    /// The artwork's creator, when the route that returned it names one.
    let creator: String?
    let setId: Int?
    /// Set for a film's artwork inside a Collection Set.
    let movie: MediuxMovieRef?
}

struct MediuxSetSummary: Codable, Sendable {
    let id: Int
    let title: String
    let creator: String
    let language: String?
    let downloadCount: Int
    let updatedAt: String?
    let url: String
}

struct MediuxSeasonRef: Codable, Sendable {
    let mediuxId: Int
    let seasonNumber: Int
    let title: String?
}

/// A title's Mediux record and its Set list (headers only).
struct MediuxTitleInfo: Codable, Sendable {
    let mediuxId: Int
    let title: String
    let year: Int?
    let sets: [MediuxSetSummary]
    let seasons: [MediuxSeasonRef]
}

/// One Set with all of its artwork.
struct MediuxSetDetail: Codable, Sendable {
    let id: Int
    let title: String
    let description: String?
    let creator: String
    let language: String?
    let edition: String?
    let downloadCount: Int
    let url: String
    let artwork: [MediuxArtwork]
}

/// What Mediux has for a title, for the Show Local panel's "On Mediux" tiles.
struct MediuxAvailability: Codable, Sendable {
    struct Season: Codable, Sendable {
        let season: Int
        let posters: Int
        let backdrops: Int
        /// Episode numbers that have at least one title card.
        let titlecardEpisodes: [Int]
    }
    let posters: Int
    let backdrops: Int
    let logos: Int
    let squareArts: Int
    let seasons: [Season]
}

// MARK: - Errors

enum MediuxError: Error, CustomStringConvertible {
    /// "Enable Mediux" is off in Settings.
    case disabled
    /// No public Mediux title for this TMDB id (404, or entity.notInMediux).
    case notOnMediux
    /// Mediux answered with an error. `reference` is error.requestId, or the
    /// cf-ray header when that is absent, for quoting to Mediux.
    case api(status: Int, code: String?, message: String?, reference: String?)
    /// 429: requests are paused until `until`.
    case rateLimited(until: Date)
    /// 503 that did not clear after one retry.
    case unavailable(reference: String?)
    case badResponse(String)

    var description: String {
        switch self {
        case .disabled:
            return "Mediux is turned off. Turn on \"Enable Mediux\" in Settings."
        case .notOnMediux:
            return "This title is not on Mediux yet."
        case .api(let status, let code, let message, let reference):
            var text = "Mediux returned HTTP \(status)"
            if let code { text += " (\(code))" }
            if let message, !message.isEmpty { text += ": \(message)" }
            if let reference { text += ". Reference: \(reference)" }
            return text + "."
        case .rateLimited(let until):
            let seconds = max(1, Int(until.timeIntervalSinceNow.rounded(.up)))
            let wait = seconds >= 90 ? "\(Int((Double(seconds) / 60).rounded(.up))) minutes" : "\(seconds) seconds"
            return "Mediux asked us to slow down. Try again in about \(wait)."
        case .unavailable(let reference):
            return "Mediux is briefly unavailable. Try again shortly." + (reference.map { " Reference: \($0)." } ?? "")
        case .badResponse(let detail):
            return "Unexpected response from Mediux: \(detail)"
        }
    }
}

// MARK: - Service

final class MediuxService: Sendable {
    static let apiHost = "https://api.mediux.io"
    static let imageHost = "https://img.mediux.io"
    static let siteHost = "https://mediux.io"

    /// "Enable Mediux" (Settings). Changeable at runtime, so behind a lock.
    private let enabledBox = FlagBox(true)
    var isEnabled: Bool { enabledBox.value }
    func setEnabled(_ on: Bool) { enabledBox.set(on) }

    private static let maxConcurrent = 4
    private let limiter: AsyncLimiter
    private let backoff = BackoffState()

    /// Mediux's own session, which never follows redirects. The TMDB-id
    /// lookup answers 302, and on Linux FoundationNetworking (Swift 6.0)
    /// following a redirect re-configures the running curl handle, which
    /// libcurl rejects (CURLE_BAD_FUNCTION_ARGUMENT, code 43) and a `try!`
    /// in EasyHandle.set(preferredReceiveBufferSize:) turns into a crash of
    /// the whole server. Declining the redirect hands the 302 back, and
    /// get(_:) follows it with a fresh request instead.
    private let session = URLSession(
        configuration: .ephemeral, delegate: NoRedirectDelegate(), delegateQueue: nil
    )

    /// ETag cache: request path -> (ETag, body).
    private let responses: LRUCache<String, CachedResponse>
    /// "movies:603" -> Mediux id (nil = not on Mediux), with when it was learnt.
    private let lookups: LRUCache<String, Lookup>

    private let lookupHit: TimeInterval = 24 * 60 * 60
    private let lookupMiss: TimeInterval = 60 * 60
    /// Longest Retry-After waited out inside a request. Longer ones pause
    /// Mediux calls and report rateLimited instead of holding the request.
    private let maxInlineWait: TimeInterval = 15

    private struct CachedResponse: Sendable {
        let etag: String
        let data: Data
    }

    private struct Lookup: Sendable {
        let mediuxId: Int?
        let at: Date
    }

    init(enabled: Bool, cacheCapacity: Int) {
        limiter = AsyncLimiter(limit: Self.maxConcurrent)
        responses = LRUCache(capacity: Self.responseCapacity(cacheCapacity))
        lookups = LRUCache(capacity: 2000)
        enabledBox.set(enabled)
    }

    private static func responseCapacity(_ cacheCapacity: Int) -> Int {
        max(300, cacheCapacity * 6)
    }

    func updateCacheCapacity(_ capacity: Int) async {
        await responses.resize(to: Self.responseCapacity(capacity))
    }

    static func setURL(_ family: MediuxFamily, id: Int) -> String {
        "\(siteHost)/\(family.setRoute)/\(id)"
    }

    // MARK: Status

    /// Reads /config to show Mediux is reachable. Returns the language list
    /// (code and name) for the preferred-languages setting.
    func languages() async throws -> [MX.Language] {
        let config: MX.Config = try await getJSON("/config")
        return config.languages ?? []
    }

    /// `images.areas.assets.jpg` in /config (ETag-cached).
    private func jpgCopiesOffered() async throws -> Bool {
        let config: MX.Config = try await getJSON("/config")
        return config.images?.areas?["assets"]?.jpg ?? false
    }

    // MARK: Titles

    /// The title's Mediux record and Set list.
    func titleInfo(_ family: MediuxFamily, tmdbId: Int) async throws -> MediuxTitleInfo {
        let detail = try await titleDetail(family, tmdbId: tmdbId)
        let sets: [MX.SetSummary] = try await getJSON("/\(family.rawValue)/\(detail.id)/sets")
        return MediuxTitleInfo(
            mediuxId: detail.id,
            title: detail.title,
            year: detail.year,
            sets: sets.map { s in
                MediuxSetSummary(
                    id: s.id, title: s.title, creator: s.creator.username,
                    language: s.language, downloadCount: s.downloadCount ?? 0,
                    updatedAt: s.updatedAt, url: Self.setURL(family, id: s.id)
                )
            },
            seasons: (detail.seasons ?? [])
                .map { MediuxSeasonRef(mediuxId: $0.id, seasonNumber: $0.seasonNumber, title: $0.title) }
                .sorted { $0.seasonNumber < $1.seasonNumber }
        )
    }

    /// The title detail, found by TMDB id.
    private func titleDetail(_ family: MediuxFamily, tmdbId: Int) async throws -> MX.TitleDetail {
        let key = "\(family.rawValue):\(tmdbId)"
        if let known = await lookups.get(key) {
            let age = Date().timeIntervalSince(known.at)
            if let id = known.mediuxId, age < lookupHit {
                return try await getJSON("/\(family.rawValue)/\(id)")
            }
            if known.mediuxId == nil, age < lookupMiss {
                throw MediuxError.notOnMediux
            }
        }
        do {
            // Follows the 302 to /{family}/{id}; the body is that title.
            let (data, finalPath) = try await get("/\(family.rawValue)/tmdb/\(tmdbId)", followRedirects: true)
            let detail: MX.TitleDetail = try Self.decode(data, path: finalPath)
            await lookups.set(key, value: Lookup(mediuxId: detail.id, at: Date()))
            return detail
        } catch let error as MediuxError {
            if case .notOnMediux = error {
                await lookups.set(key, value: Lookup(mediuxId: nil, at: Date()))
            }
            throw error
        }
    }

    // MARK: Sets

    func setDetail(_ family: MediuxFamily, setId: Int) async throws -> MediuxSetDetail {
        let path = "/\(family.setRoute)/\(setId)"
        let url = Self.setURL(family, id: setId)
        switch family {
        case .show:
            let s: MX.ShowSet = try await getJSON(path)
            return MediuxSetDetail(
                id: s.id, title: s.title, description: s.description, creator: s.creator.username,
                language: s.language, edition: nil, downloadCount: s.downloadCount ?? 0, url: url,
                artwork: Self.artwork(showSet: s)
            )
        case .movie:
            let s: MX.MovieSet = try await getJSON(path)
            var art: [MediuxArtwork] = []
            Self.appendTitleSlots(s.movie.poster, s.movie.backdrop, s.movie.logo, s.movie.squareArt,
                                  creator: s.creator.username, setId: s.id, movie: nil, to: &art)
            return MediuxSetDetail(
                id: s.id, title: s.title, description: s.description, creator: s.creator.username,
                language: s.language, edition: s.edition, downloadCount: s.downloadCount ?? 0, url: url,
                artwork: art
            )
        case .collection:
            let s: MX.CollectionSet = try await getJSON(path)
            var art: [MediuxArtwork] = []
            let c = s.collection
            Self.appendTitleSlots(c.poster, c.backdrop, c.logo, c.squareArt,
                                  creator: s.creator.username, setId: s.id, movie: nil, to: &art)
            for m in c.movies ?? [] {
                let ref = MediuxMovieRef(mediuxId: m.id, title: m.title, year: m.year)
                Self.appendTitleSlots(m.poster, m.backdrop, m.logo, m.squareArt,
                                      creator: s.creator.username, setId: s.id, movie: ref, to: &art)
            }
            return MediuxSetDetail(
                id: s.id, title: s.title, description: s.description, creator: s.creator.username,
                language: s.language, edition: s.edition, downloadCount: s.downloadCount ?? 0, url: url,
                artwork: art
            )
        }
    }

    private static func artwork(showSet s: MX.ShowSet) -> [MediuxArtwork] {
        var art: [MediuxArtwork] = []
        let creator = s.creator.username
        appendTitleSlots(s.show.poster, s.show.backdrop, s.show.logo, s.show.squareArt,
                         creator: creator, setId: s.id, movie: nil, to: &art)
        for season in (s.show.seasons ?? []).sorted(by: { $0.seasonNumber < $1.seasonNumber }) {
            let n = season.seasonNumber
            if let p = season.poster {
                art.append(item(p, .seasonPoster, season: n, creator: creator, setId: s.id))
            }
            if let b = season.backdrop {
                art.append(item(b, .seasonBackdrop, season: n, creator: creator, setId: s.id))
            }
            for ep in (season.episodes ?? []).sorted(by: { $0.episodeNumber < $1.episodeNumber }) {
                if let t = ep.titlecard {
                    art.append(item(t, .titlecard, season: n, episode: ep.episodeNumber,
                                    episodeTitle: ep.title, creator: creator, setId: s.id))
                }
            }
        }
        return art
    }

    private static func appendTitleSlots(
        _ poster: MX.AssetImage?, _ backdrop: MX.AssetImage?, _ logo: MX.AssetImage?, _ squareArt: MX.AssetImage?,
        creator: String, setId: Int, movie: MediuxMovieRef?, to art: inout [MediuxArtwork]
    ) {
        if let poster { art.append(item(poster, .poster, creator: creator, setId: setId, movie: movie)) }
        if let backdrop { art.append(item(backdrop, .backdrop, creator: creator, setId: setId, movie: movie)) }
        if let logo { art.append(item(logo, .logo, creator: creator, setId: setId, movie: movie)) }
        if let squareArt { art.append(item(squareArt, .squareArt, creator: creator, setId: setId, movie: movie)) }
    }

    private static func item(
        _ i: MX.AssetImage, _ kind: MediuxAssetKind, season: Int? = nil, episode: Int? = nil,
        episodeTitle: String? = nil, creator: String?, setId: Int?, movie: MediuxMovieRef? = nil
    ) -> MediuxArtwork {
        MediuxArtwork(
            id: i.id, ext: i.extension, kind: kind, season: season, episode: episode,
            episodeTitle: episodeTitle, language: i.language, edition: i.edition,
            width: i.width, height: i.height, fileSize: i.fileSize,
            creator: creator, setId: setId, movie: movie
        )
    }

    private static func item(
        _ a: MX.Asset, _ kind: MediuxAssetKind, season: Int? = nil, episode: Int? = nil, episodeTitle: String? = nil
    ) -> MediuxArtwork {
        MediuxArtwork(
            id: a.id, ext: a.extension, kind: kind, season: season, episode: episode,
            episodeTitle: episodeTitle, language: a.language, edition: a.edition,
            width: a.width, height: a.height, fileSize: a.fileSize,
            creator: a.creator?.username, setId: a.set?.id, movie: nil
        )
    }

    // MARK: Artwork by slot

    /// Every public poster, backdrop, logo and square art for the title,
    /// in or out of a Set, newest first within each slot.
    func titleArtwork(_ family: MediuxFamily, tmdbId: Int) async throws -> [MediuxArtwork] {
        let detail = try await titleDetail(family, tmdbId: tmdbId)
        let a: MX.TitleAssets = try await getJSON("/\(family.rawValue)/\(detail.id)/assets")
        var art: [MediuxArtwork] = []
        art += (a.posters ?? []).map { Self.item($0, .poster) }
        art += (a.backdrops ?? []).map { Self.item($0, .backdrop) }
        art += (a.logos ?? []).map { Self.item($0, .logo) }
        art += (a.squareArts ?? []).map { Self.item($0, .squareArt) }
        return art
    }

    /// Every public season poster, season backdrop and title card for one
    /// season. `seasonId` is the Mediux season id from titleInfo.
    func seasonArtwork(seasonId: Int, seasonNumber: Int, episodeTitles: [Int: String] = [:]) async throws -> [MediuxArtwork] {
        let a: MX.SeasonAssets = try await getJSON("/seasons/\(seasonId)/assets")
        var art: [MediuxArtwork] = []
        art += (a.posters ?? []).map { Self.item($0, .seasonPoster, season: seasonNumber) }
        art += (a.backdrops ?? []).map { Self.item($0, .seasonBackdrop, season: seasonNumber) }
        for ep in (a.episodes ?? []).sorted(by: { $0.episodeNumber < $1.episodeNumber }) {
            art += (ep.titlecards ?? []).map {
                Self.item($0, .titlecard, season: seasonNumber, episode: ep.episodeNumber,
                          episodeTitle: episodeTitles[ep.episodeNumber])
            }
        }
        return art
    }

    /// Episode titles for one season of a show, keyed by episode number,
    /// from the (ETag-cached) show detail.
    func episodeTitles(tmdbShowId: Int, seasonNumber: Int) async -> [Int: String] {
        guard let detail = try? await titleDetail(.show, tmdbId: tmdbShowId),
              let season = detail.seasons?.first(where: { $0.seasonNumber == seasonNumber }) else { return [:] }
        var titles: [Int: String] = [:]
        for ep in season.episodes ?? [] {
            if let t = ep.title { titles[ep.episodeNumber] = t }
        }
        return titles
    }

    /// Counts of what Mediux has for the title. For a show this reads each
    /// season's assets (at most maxConcurrent at a time).
    func availability(_ family: MediuxFamily, tmdbId: Int) async throws -> MediuxAvailability {
        let detail = try await titleDetail(family, tmdbId: tmdbId)
        let a: MX.TitleAssets = try await getJSON("/\(family.rawValue)/\(detail.id)/assets")

        var seasons: [MediuxAvailability.Season] = []
        if family == .show, let list = detail.seasons, !list.isEmpty {
            seasons = try await withThrowingTaskGroup(
                of: MediuxAvailability.Season.self, returning: [MediuxAvailability.Season].self
            ) { group in
                for s in list {
                    group.addTask {
                        let sa: MX.SeasonAssets = try await self.getJSON("/seasons/\(s.id)/assets")
                        let episodes = (sa.episodes ?? [])
                            .filter { !($0.titlecards ?? []).isEmpty }
                            .map(\.episodeNumber)
                            .sorted()
                        return MediuxAvailability.Season(
                            season: s.seasonNumber,
                            posters: sa.posters?.count ?? 0,
                            backdrops: sa.backdrops?.count ?? 0,
                            titlecardEpisodes: episodes
                        )
                    }
                }
                var out: [MediuxAvailability.Season] = []
                for try await s in group { out.append(s) }
                return out.sorted { $0.season < $1.season }
            }
        }
        return MediuxAvailability(
            posters: a.posters?.count ?? 0,
            backdrops: a.backdrops?.count ?? 0,
            logos: a.logos?.count ?? 0,
            squareArts: a.squareArts?.count ?? 0,
            seasons: seasons
        )
    }

    /// TMDB id, title and year of a Mediux movie, for saving a film's
    /// artwork from a Collection Set into that film's folder.
    func movieForSave(mediuxId: Int) async throws -> (tmdbId: Int, title: String, year: Int?) {
        let d: MX.TitleDetail = try await getJSON("/movies/\(mediuxId)")
        guard let raw = d.externalIds?.tmdb, let tmdbId = Int(raw) else {
            throw MediuxError.badResponse("Mediux has no TMDB id for \"\(d.title)\"")
        }
        return (tmdbId, d.title, d.year)
    }

    // MARK: Images

    /// The original file for saving. `ext` is the original's extension.
    /// The image converter cannot read AVIF, so an AVIF original is saved
    /// from Mediux's JPG copy, when /config says JPG copies are offered.
    func original(assetId: String, ext: String) async throws -> Data {
        guard isEnabled else { throw MediuxError.disabled }
        guard Self.isSafeId(assetId) else { throw MediuxError.badResponse("invalid asset id") }
        let ext = ext.lowercased()
        guard Self.allowedExtensions.contains(ext) else {
            throw MediuxError.badResponse("unsupported image type .\(ext)")
        }
        var path = "/assets/original/\(assetId).\(ext)"
        if ext == "avif" {
            guard try await jpgCopiesOffered() else {
                throw MediuxError.badResponse("this image is AVIF only, which cannot be converted here")
            }
            path = "/assets/jpg/\(assetId).jpg"
        }
        guard let url = URL(string: Self.imageHost + path) else {
            throw MediuxError.badResponse("bad image URL")
        }
        let (data, response) = try await send(URLRequest(url: url, timeoutInterval: 120), accept: "image/*")
        guard response.statusCode == 200 else {
            throw Self.error(from: data, response: response)
        }
        guard !data.isEmpty else { throw MediuxError.badResponse("empty image") }
        return data
    }

    static let allowedExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "avif", "svg"]

    /// Asset ids are lowercase UUIDs. Restricting the characters keeps an id
    /// from altering the request path.
    static func isSafeId(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    // MARK: Transport

    private func getJSON<T: Decodable>(_ path: String) async throws -> T {
        let (data, finalPath) = try await get(path, followRedirects: false)
        return try Self.decode(data, path: finalPath)
    }

    private static func decode<T: Decodable>(_ data: Data, path: String) throws -> T {
        do {
            return try JSONDecoder().decode(MX.Envelope<T>.self, from: data).data
        } catch {
            throw MediuxError.badResponse("could not read \(path): \(error)")
        }
    }

    /// GETs an API path with ETag revalidation. Returns the body and the
    /// path that answered (after a lookup redirect).
    private func get(_ path: String, followRedirects: Bool, redirectsLeft: Int = 2) async throws -> (Data, String) {
        guard isEnabled else { throw MediuxError.disabled }
        guard let url = URL(string: Self.apiHost + path) else { throw MediuxError.badResponse("bad path \(path)") }

        var request = URLRequest(url: url, timeoutInterval: 30)
        let cached = await responses.get(path)
        if let cached { request.setValue(cached.etag, forHTTPHeaderField: "If-None-Match") }

        let (data, response) = try await send(request, accept: "application/json")

        // Redirects are not followed by the session (see `session`), so the
        // path that answered is the one requested; response.url is used in
        // case a future URLSession does follow one.
        let answeredPath = response.url.map(Self.pathOf) ?? path

        switch response.statusCode {
        case 200:
            if let etag = Self.header("ETag", in: response) {
                await responses.set(answeredPath, value: CachedResponse(etag: etag, data: data))
            }
            return (data, answeredPath)
        case 304:
            if let cached { return (cached.data, path) }
            // Only possible if Mediux answered 304 to a request without a
            // validator; nothing to reuse.
            throw MediuxError.badResponse("304 for \(path) with no cached copy")
        case 301, 302, 303, 307, 308:
            guard followRedirects, redirectsLeft > 0,
                  let location = Self.header("Location", in: response) else {
                throw MediuxError.badResponse("unexpected redirect from \(path)")
            }
            let next = location.hasPrefix("http") ? (URL(string: location).map(Self.pathOf) ?? location) : location
            return try await get(next, followRedirects: false, redirectsLeft: redirectsLeft - 1)
        case 404, 410:
            if let code = Self.errorBody(data)?.code, code != "resource.notFound", code != "resource.gone" {
                throw Self.error(from: data, response: response)
            }
            throw MediuxError.notOnMediux
        case 422 where Self.errorBody(data)?.code == "entity.notInMediux":
            throw MediuxError.notOnMediux
        default:
            throw Self.error(from: data, response: response)
        }
    }

    /// Sends one request within the concurrency limit, handling 429 and 503
    /// as the Mediux skill describes. Any other status is returned.
    private func send(_ original: URLRequest, accept: String) async throws -> (Data, HTTPURLResponse) {
        var request = original
        request.httpMethod = "GET"
        // Revalidation is done here with our own ETag cache, so URLSession's
        // cache must not answer (or swallow a 304) on its own.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("Arya (self-hosted artwork manager)", forHTTPHeaderField: "User-Agent")

        var retried = false
        while true {
            if let until = await backoff.pausedUntil() { throw MediuxError.rateLimited(until: until) }

            await limiter.acquire()
            let result: (Data, URLResponse)
            do {
                result = try await session.asyncData(for: request)
            } catch {
                await limiter.release()
                throw error
            }
            await limiter.release()

            guard let http = result.1 as? HTTPURLResponse else {
                throw MediuxError.badResponse("no HTTP response")
            }
            let retryAfter = Self.header("Retry-After", in: http).flatMap { TimeInterval($0) }

            switch http.statusCode {
            case 429:
                // Without Retry-After the 429 came from the network edge:
                // back off for at least 10 minutes.
                let wait = retryAfter ?? 600
                if !retried && wait <= maxInlineWait {
                    retried = true
                    try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    continue
                }
                let until = Date().addingTimeInterval(wait)
                await backoff.pause(until: until)
                throw MediuxError.rateLimited(until: until)
            case 503:
                if !retried, let wait = retryAfter, wait <= maxInlineWait {
                    retried = true
                    try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    continue
                }
                throw MediuxError.unavailable(reference: Self.reference(result.0, http))
            default:
                return (result.0, http)
            }
        }
    }

    private static func errorBody(_ data: Data) -> MX.ErrorBody? {
        (try? JSONDecoder().decode(MX.ErrorEnvelope.self, from: data))?.error
    }

    private static func reference(_ data: Data, _ response: HTTPURLResponse) -> String? {
        errorBody(data)?.requestId ?? header("cf-ray", in: response)
    }

    private static func error(from data: Data, response: HTTPURLResponse) -> MediuxError {
        let body = errorBody(data)
        return .api(status: response.statusCode, code: body?.code, message: body?.message,
                    reference: body?.requestId ?? header("cf-ray", in: response))
    }

    /// Case-insensitive header lookup that works the same on Linux and macOS.
    private static func header(_ name: String, in response: HTTPURLResponse) -> String? {
        for (key, value) in response.allHeaderFields {
            if let k = key as? String, k.caseInsensitiveCompare(name) == .orderedSame {
                return value as? String
            }
        }
        return nil
    }

    private static func pathOf(_ url: URL) -> String {
        url.path.isEmpty ? "/" : url.path
    }
}

// MARK: - Session delegate

/// Declines every redirect so the 302 reaches MediuxService.get(_:), which
/// follows it with a new request (see MediuxService.session).
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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

// MARK: - Concurrency helpers

/// Lets at most `limit` callers through at once; the rest wait in order.
private actor AsyncLimiter {
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { available = max(1, limit) }

    func acquire() async {
        if available > 0 {
            available -= 1
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }

    func release() {
        if waiters.isEmpty {
            available += 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Shared 429 pause: while it lasts, no request goes to Mediux.
private actor BackoffState {
    private var until: Date?

    func pausedUntil() -> Date? {
        guard let until else { return nil }
        if until <= Date() {
            self.until = nil
            return nil
        }
        return until
    }

    func pause(until date: Date) {
        if let current = until, current > date { return }
        until = date
    }
}

/// Lock-protected Bool, so MediuxService stays Sendable while the
/// "Enable Mediux" setting can change.
private final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool

    init(_ initial: Bool) { stored = initial }

    var value: Bool {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    func set(_ newValue: Bool) {
        lock.lock(); defer { lock.unlock() }
        stored = newValue
    }
}
