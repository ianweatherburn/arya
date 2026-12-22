//
//  DownloadController.swift
//  Arya
//
//  POST /api/download
//  Downloads the original image from TMDB, normalises format and optionally
//  flips it (ImageProcessor / libvips), then writes it under ASSET_PATH using
//  Kometa asset names so the Plex scanner recognises it later.
//
//  Folder layout (confirmed against the live Kometa library):
//    <ASSET_PATH>/<shows|movies>/<Title (Year) {tmdb-ID}>/<assetname>.<ext>
//  Collections use the plain collection name, as Kometa expects, and reuse
//  an existing folder wherever it is (see AssetFolderResolver):
//    <ASSET_PATH>/movies/The Lord of the Rings Collection/poster.<ext>
//
//  Asset names by image type, matching the scanner's prefix matching:
//    poster   -> poster.<ext>
//    backdrop -> background.<ext>
//    logo     -> logo.<ext>
//
//  Existing files: if <assetname>.png/.jpg/.jpeg already exists, the request's
//  onConflict decides. "ask" (default) replies 409 with the clashing names and
//  saves nothing, so the UI can ask the user. "overwrite" removes those files
//  and writes <assetname>.<ext>. "duplicate" keeps them and writes the next
//  free name (poster_1.jpg ...). The overwriteExistingDownloads preference
//  turns "ask" into "overwrite" (same rules as Mediux saves; see
//  SaveConflictMode in FileStore.swift). The check runs before the TMDB fetch, so an
//  "ask" round trip costs no image download.
//

import Vapor

struct DownloadController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        routes.post("download", use: download)
    }

    @Sendable
    func download(req: Request) async throws -> Response {
        let state = try req.appStateOrAbort()
        let body = try req.content.decode(DownloadRequest.self)

        guard let mediaType = MediaType(rawValue: body.mediaType) else {
            throw Abort(.badRequest, reason: "Invalid mediaType.")
        }

        // Asset base name from the image type.
        let imageType = body.imageType.lowercased()
        let assetBaseName: String
        switch imageType {
        case "poster":   assetBaseName = "poster"
        case "backdrop": assetBaseName = "background"
        case "logo":     assetBaseName = "logo"
        default:
            throw Abort(.badRequest, reason: "Invalid imageType. Use poster, backdrop, or logo.")
        }

        // Destination folder: "movies/The Matrix (1999) {tmdb-603}" for
        // titles; for a collection its existing folder wherever it is, else
        // "movies/The Lord of the Rings Collection" (name only, no ID).
        let isCollection = (mediaType == .collection)
        let resolved = ResolvedItem(
            tmdbId: body.tmdbId, title: body.title,
            year: isCollection ? "" : body.year, isCollection: isCollection
        )
        let subdirectory = AssetFolderResolver.saveSubdirectory(
            assetRoot: state.config.assetPath, item: resolved,
            mediaType: mediaType, collectionKind: body.collectionKind
        )

        // Collision handling, decided before fetching anything from TMDB.
        let prefs = await state.configStore.preferences()
        guard let mode = SaveConflictMode.resolve(
            body.onConflict, alwaysOverwrite: prefs.overwriteExistingDownloads
        ) else {
            throw Abort(.badRequest, reason: "Invalid onConflict. Use ask, overwrite, or duplicate.")
        }

        let folderURL = URL(fileURLWithPath: state.config.assetPath)
            .appendingPathComponent(subdirectory)
        let existing = FileStore.existingAssetFiles(in: folderURL, baseName: assetBaseName)

        if mode == .ask && !existing.isEmpty {
            return try await DownloadConflictResponse(
                conflict: true, existing: existing, folder: subdirectory
            ).encodeResponse(status: .conflict, for: req)
        }

        // Download original bytes, then process (convert + optional flip).
        let original = try await state.tmdb.downloadOriginalData(path: body.imagePath)
        let processed = try await state.imageProcessor.processForDownload(
            original, flip: body.flip ?? false
        )

        let fileName = "\(assetBaseName).\(processed.fileExtension)"

        var replaced: [String] = []
        let overwrite = (mode == .overwrite)
        if overwrite {
            try FileStore.removeForOverwrite(existing, keeping: fileName, in: folderURL)
            replaced = existing
        }

        let savedURL = try state.fileStore.writeFile(
            data: processed.data, filename: fileName, subdirectory: subdirectory,
            overwrite: overwrite
        )

        // Compute the path relative to ASSET_PATH for the response.
        let rootPrefix = state.config.assetPath.hasSuffix("/")
            ? state.config.assetPath
            : state.config.assetPath + "/"
        let relative = savedURL.path.hasPrefix(rootPrefix)
            ? String(savedURL.path.dropFirst(rootPrefix.count))
            : savedURL.path

        let replacedNote = replaced.isEmpty ? "" : " (replaced \(replaced.joined(separator: ", ")))"
        req.logger.info("Downloaded \(imageType) to \(savedURL.path)\(replacedNote)")

        return try await DownloadResponse(
            savedPath: savedURL.path,
            relativePath: relative,
            fileName: savedURL.lastPathComponent,
            folder: subdirectory,
            replaced: replaced.isEmpty ? nil : replaced
        ).encodeResponse(for: req)
    }
}
