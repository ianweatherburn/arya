//
//  SearchController.swift
//  Arya
//
//  Search, image-metadata, and thumbnail-proxy endpoints.
//

import Vapor

struct SearchController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        routes.get("search", use: search)
    }

    @Sendable
    func search(req: Request) async throws -> [SearchResultDTO] {
        let state = try req.appStateOrAbort()

        guard let query = req.query[String.self, at: "q"], !query.isEmpty else {
            throw Abort(.badRequest, reason: "Missing search query 'q'.")
        }
        let typeRaw = req.query[String.self, at: "type"] ?? "movie"
        guard let mediaType = MediaType(rawValue: typeRaw) else {
            throw Abort(.badRequest, reason: "Invalid 'type'. Use tv, movie, or collection.")
        }

        let conn = await state.connection()
        let results = try await state.tmdb.searchMedia(
            query: query, mediaType: mediaType, apiKey: conn.tmdbAPIKey
        )

        // Record history (best-effort; a persistence hiccup shouldn't fail search).
        try? await state.configStore.addToSearchHistory(searchText: query, mediaType: mediaType)

        return results.map { SearchResultDTO(from: $0, mediaType: mediaType) }
    }
}

struct ImageController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        routes.get("images", ":type", ":id", use: images)
    }

    @Sendable
    func images(req: Request) async throws -> ImagesResponseDTO {
        let state = try req.appStateOrAbort()

        guard let typeRaw = req.parameters.get("type"),
              let mediaType = MediaType(rawValue: typeRaw) else {
            throw Abort(.badRequest, reason: "Invalid media type.")
        }
        guard let id = req.parameters.get("id", as: Int.self) else {
            throw Abort(.badRequest, reason: "Invalid id.")
        }

        // tv -> /tv/{id}/images, movie -> /movie/{id}/images, collection ->
        // /collection/{id}/images (posters and backdrops; TMDB has no
        // collection logos). The id must match the type: a collection id
        // sent as a movie is a different (or no) movie.
        let conn = await state.connection()
        let response: TMDBImagesResponse
        do {
            response = try await state.tmdb.getImages(
                itemId: id, mediaType: mediaType,
                languages: Constants.Services.TMDB.languages, apiKey: conn.tmdbAPIKey
            )
        } catch let error as TMDBService.TMDBRequestError {
            throw Abort(.badGateway, reason: error.description)
        }

        return ImagesResponseDTO(
            id: response.id,
            posters: response.posters.map(ImageDTO.init),
            backdrops: response.backdrops.map(ImageDTO.init),
            logos: response.logos.map(ImageDTO.init)
        )
    }
}

struct ThumbnailController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        routes.get("thumb", use: thumb)
    }

    @Sendable
    func thumb(req: Request) async throws -> Response {
        let state = try req.appStateOrAbort()

        guard let path = req.query[String.self, at: "path"], !path.isEmpty else {
            throw Abort(.badRequest, reason: "Missing 'path'.")
        }
        let sizeRaw = req.query[String.self, at: "size"] ?? "w342"
        let size = TMDBService.ImageSize(rawValue: sizeRaw) ?? .w342

        guard let data = await state.tmdb.loadImage(path: path, size: size) else {
            throw Abort(.notFound, reason: "Image not found.")
        }

        // TMDB does not rasterise SVG logos for sized requests: any size
        // prefix (including w342) still returns the original SVG bytes
        // unchanged. Hardcoding image/jpeg here caused browsers to reject
        // those responses as a broken image, since the bytes are SVG/XML,
        // not a JPEG. Detect the real format instead of trusting the size
        // parameter.
        var headers = HTTPHeaders()
        headers.add(name: .contentType, value: Self.contentType(for: data, path: path))
        headers.add(name: .cacheControl, value: "private, max-age=3600")
        return Response(status: .ok, headers: headers, body: .init(data: data))
    }

    /// Sniffs the response bytes for a format signature, falling back to the
    /// requested path's extension if sniffing is inconclusive. Mirrors the
    /// byte-sniffing ImageProcessor uses on the download path, kept separate
    /// here since this only needs to pick a Content-Type header, not decode.
    private static func contentType(for data: Data, path: String) -> String {
        let headerSize = min(data.count, 1024)
        if headerSize > 0,
           let header = String(data: data.prefix(headerSize), encoding: .utf8),
           header.contains("<svg") || header.contains("<?xml") {
            return "image/svg+xml"
        }
        if data.count >= 8,
           data[data.startIndex] == 0x89, data[data.startIndex + 1] == 0x50,
           data[data.startIndex + 2] == 0x4E, data[data.startIndex + 3] == 0x47 {
            return "image/png"
        }
        let lowerPath = path.lowercased()
        if lowerPath.hasSuffix(".svg") { return "image/svg+xml" }
        if lowerPath.hasSuffix(".png") { return "image/png" }
        return "image/jpeg"
    }
}
