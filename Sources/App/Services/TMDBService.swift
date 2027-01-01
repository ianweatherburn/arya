//
//  TMDBService.swift
//  Arya
//
//  TMDB API client with response and thumbnail caching. Image conversion and
//  flipping are done by ImageProcessor.
//
//  NOTE: On Linux, URLSession lives in the FoundationNetworking module, which
//  must be imported separately from Foundation. The #if canImport guard keeps
//  the same source compiling on both macOS (for local development) and Linux
//  (the container).
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class TMDBService: Sendable {
    private let baseURL = Constants.Services.TMDB.baseURL
    private let imageBaseURL = Constants.Services.TMDB.imageURL

    enum ImageSize: String, Sendable {
        case w92, w154, w185, w342, w500, w780, w1280, original
    }

    // MARK: - Caches
    let searchCache: LRUCache<SearchCacheKey, [TMDBMediaItem]>
    let imageMetadataCache: LRUCache<ImageMetadataCacheKey, TMDBImagesResponse>
    let thumbnailCache: LRUCache<ThumbnailCacheKey, Data>

    init(cacheCapacity: Int, thumbnailMultiplier: Int) {
        searchCache = LRUCache(capacity: cacheCapacity)
        imageMetadataCache = LRUCache(capacity: cacheCapacity)
        thumbnailCache = LRUCache(capacity: cacheCapacity * thumbnailMultiplier)
    }

    func updateCacheCapacity(_ capacity: Int, thumbnailMultiplier: Int) async {
        await searchCache.resize(to: capacity)
        await imageMetadataCache.resize(to: capacity)
        await thumbnailCache.resize(to: capacity * thumbnailMultiplier)
    }

    // MARK: - Key check

    /// Verifies an API key against TMDB's lightweight /configuration
    /// endpoint. Throws with TMDB's status code when the key is rejected.
    func validateKey(_ apiKey: String) async throws {
        let urlString = "\(baseURL)/configuration?api_key=\(apiKey.percentEncodedQueryValue)"
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        let (_, response) = try await URLSession.shared.asyncData(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw TMDBKeyError.rejected(status)
        }
    }

    enum TMDBRequestError: Error, CustomStringConvertible {
        case http(Int, String?)
        var description: String {
            switch self {
            case .http(let code, let message):
                return "TMDB returned HTTP \(code)" + (message.map { ": \($0)" } ?? ".")
            }
        }
    }

    enum TMDBKeyError: Error, CustomStringConvertible {
        case rejected(Int)
        var description: String {
            switch self {
            case .rejected(401): return "TMDB rejected the API key (HTTP 401)."
            case .rejected(let code): return "TMDB returned HTTP \(code)."
            }
        }
    }

    // MARK: - Search

    func searchMedia(
        query: String,
        mediaType: MediaType,
        apiKey: String,
        forceRefresh: Bool = false
    ) async throws -> [TMDBMediaItem] {
        let cacheKey = SearchCacheKey(query: query.lowercased(), mediaType: mediaType)

        if !forceRefresh, let cached = await searchCache.get(cacheKey) {
            return cached
        }

        let encodedQuery = query.percentEncodedQueryValue
        let urlString = "\(baseURL)/search/\(mediaType.rawValue)?api_key=\(apiKey)&query=\(encodedQuery)"

        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }

        let (data, _) = try await URLSession.shared.asyncData(from: url)
        let response = try JSONDecoder().decode(TMDBSearchResponse.self, from: data)

        await searchCache.set(cacheKey, value: response.results)
        return response.results
    }

    /// One title by TMDB id (/movie/{id}, /tv/{id}, /collection/{id}), in
    /// the same shape as a search result. Used when a poster in the library
    /// grid is tapped.
    func details(id: Int, mediaType: MediaType, apiKey: String) async throws -> TMDBMediaItem {
        let urlString = "\(baseURL)/\(mediaType.rawValue)/\(id)?api_key=\(apiKey.percentEncodedQueryValue)"
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        let (data, response) = try await URLSession.shared.asyncData(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode == 404 {
            throw URLError(.fileDoesNotExist)
        }
        return try JSONDecoder().decode(TMDBMediaItem.self, from: data)
    }

    // MARK: - Image Metadata

    func getImages(
        itemId: Int,
        mediaType: MediaType,
        languages: [String],
        apiKey: String
    ) async throws -> TMDBImagesResponse {
        let cacheKey = ImageMetadataCacheKey(itemId: itemId, mediaType: mediaType, languages: languages)

        if let cached = await imageMetadataCache.get(cacheKey) {
            return cached
        }

        let includeLanguages = (languages.isEmpty ? "" : languages.joined(separator: ",") + ",") + "null"
        let urlString = "\(baseURL)/" +
            "\(mediaType.rawValue)/" +
            "\(itemId)/" +
            "images?api_key=\(apiKey)" +
            "&include_image_language=\(includeLanguages)"

        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }

        let (data, urlResponse) = try await URLSession.shared.asyncData(from: url)
        // TMDB answers errors (bad id, wrong type, bad key) with a JSON body
        // of status_code / status_message, which would otherwise surface as
        // a confusing decode error ("No such key 'id'").
        let status = (urlResponse as? HTTPURLResponse)?.statusCode ?? 200
        guard status == 200 else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["status_message"] as? String
            throw TMDBRequestError.http(status, message)
        }
        var response = try JSONDecoder().decode(TMDBImagesResponse.self, from: data)

        // Sort by area (width x height) descending.
        response = TMDBImagesResponse(
            id: response.id,
            posters: response.posters.sorted { ($0.width * $0.height) > ($1.width * $1.height) },
            backdrops: response.backdrops.sorted { ($0.width * $0.height) > ($1.width * $1.height) },
            logos: response.logos.sorted { ($0.width * $0.height) > ($1.width * $1.height) }
        )

        await imageMetadataCache.set(cacheKey, value: response)
        return response
    }

    // MARK: - Thumbnails (for the gallery grid)

    func loadImage(path: String, size: ImageSize = .w342) async -> Data? {
        let cacheKey = ThumbnailCacheKey(path: path, size: size.rawValue)

        // Cache every sized rendition (the results list uses w185, the
        // gallery w342). Originals are download-only and never cached.
        let cacheable = size != .original
        if cacheable, let cached = await thumbnailCache.get(cacheKey) {
            return cached
        }

        // TMDB never resizes the actual .svg asset: any size prefix other
        // than "original" 404s on an .svg file_path. It does separately
        // publish a PNG rendition of every SVG logo at the same file_path
        // with the extension swapped to .png, and that one accepts any size
        // like a normal raster image (confirmed in TMDB's image docs). Use
        // the PNG rendition for thumbnails so sized requests keep working;
        // the download path still fetches the real .svg (see
        // downloadOriginalData) so the vector source is what gets converted.
        let requestPath = path.lowercased().hasSuffix(".svg")
            ? String(path.dropLast(4)) + ".png"
            : path

        let urlString = "\(imageBaseURL)/\(size.rawValue)\(requestPath)"
        guard let url = URL(string: urlString) else { return nil }

        do {
            let (data, response) = try await URLSession.shared.asyncData(from: url)
            // Never cache (or serve) an error body as an image.
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            if cacheable {
                await thumbnailCache.set(cacheKey, value: data)
            }
            return data
        } catch {
            return nil
        }
    }

    // MARK: - Full-resolution download

    /// Downloads the original image data from TMDB. Format normalisation
    /// (WebP/SVG -> PNG) and optional horizontal flip are performed by the
    /// caller via ImageProcessor, keeping this method pure networking.
    func downloadOriginalData(path: String) async throws -> Data {
        let urlString = "\(imageBaseURL)/original\(path)"
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        let (data, _) = try await URLSession.shared.asyncData(from: url)
        return data
    }
}

// MARK: - URLSession async bridge

/// On Linux, the async `data(from:)` API is not consistently available across
/// swift-corelibs-foundation versions. This wrapper provides a uniform
/// async/await interface backed by the completion-handler API, which is
/// available on both platforms.
///
/// The bridge is cancellation-aware. A bare `withCheckedThrowingContinuation`
/// does not propagate Swift task cancellation to the underlying
/// `URLSessionTask`, so when a client disconnects mid-request (or a parent task
/// is cancelled) the HTTP request carries on to completion, holding a
/// connection and a thread for as long as the server takes to answer. With a
/// long sequential batch such as a Plex artwork upload that is the difference
/// between abandoning the work and leaking it.
extension URLSession {
    func asyncData(from url: URL) async throws -> (Data, URLResponse) {
        try await asyncData(for: URLRequest(url: url))
    }

    func asyncData(for request: URLRequest) async throws -> (Data, URLResponse) {
        let box = URLSessionTaskBox()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = self.dataTask(with: request) { data, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    guard let data, let response else {
                        continuation.resume(throwing: URLError(.badServerResponse))
                        return
                    }
                    continuation.resume(returning: (data, response))
                }
                box.store(task)
                task.resume()
            }
        } onCancel: {
            box.cancel()
        }
    }
}

/// Holds the in-flight `URLSessionTask` so the cancellation handler can reach
/// it.
///
/// `@unchecked Sendable` because `URLSessionTask` is not `Sendable` on every
/// platform, but `cancel()` is documented as safe to call from any thread. The
/// lock closes the window where cancellation arrives before `dataTask(with:)`
/// has returned: in that case `store` cancels the task on arrival rather than
/// letting it run unobserved.
private final class URLSessionTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var isCancelled = false

    func store(_ task: URLSessionTask) {
        lock.lock()
        if isCancelled {
            lock.unlock()
            task.cancel()
            return
        }
        self.task = task
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let inFlight = task
        task = nil
        lock.unlock()
        inFlight?.cancel()
    }
}
