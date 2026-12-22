//
//  PlexController.swift
//  Arya
//
//  GET  /api/plex/status      — { configured, server }
//  GET  /api/plex/libraries   — list Plex libraries (drives the settings picker)
//  POST /api/plex/scan        — resolve targets, scan assets, return task list
//  POST /api/plex/upload      — upload the selected subset, remove Overlay label
//

import Vapor

struct PlexStatusDTO: Content {
    let configured: Bool
    let server: String
}

struct PlexController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        let plex = routes.grouped("plex")
        plex.get("status", use: status)
        plex.get("libraries", use: libraries)
        plex.post("scan", use: scan)
        plex.post("upload", use: upload)
    }

    @Sendable
    func status(req: Request) async throws -> PlexStatusDTO {
        let conn = await (try req.appStateOrAbort()).connection()
        return PlexStatusDTO(configured: conn.plexConfigured, server: conn.plexServer)
    }

    // MARK: - Libraries

    @Sendable
    func libraries(req: Request) async throws -> [PlexLibraryDTO] {
        let state = try req.appStateOrAbort()
        let conn = await state.connection()
        try conn.requirePlex()
        let libs = try await state.plex.fetchLibraries(
            server: conn.plexServer, token: conn.plexToken
        )
        return libs.map(PlexLibraryDTO.init)
    }

    // MARK: - Scan

    @Sendable
    func scan(req: Request) async throws -> PlexScanResponse {
        let state = try req.appStateOrAbort()
        let body = try req.content.decode(PlexScanRequest.self)
        let conn = await state.connection()
        try conn.requirePlex()

        let (effectiveType, _) = try resolveEffectiveType(
            mediaType: body.mediaType, collectionKind: body.collectionKind
        )

        let (targets, targetWarnings) = try await resolveTargets(
            state: state, effectiveType: effectiveType, uhd: body.uhd
        )

        let isCollection = MediaType(rawValue: body.mediaType) == .collection
        let searchTitle = body.searchTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = ResolvedItem(
            tmdbId: body.tmdbId, title: body.title,
            year: isCollection ? "" : body.year, isCollection: isCollection,
            searchTitle: (searchTitle?.isEmpty ?? true) ? nil : searchTitle,
            searchYear: body.searchYear?.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let service = PlexUpdateService(
            plex: state.plex, assetRoot: state.config.assetPath, logger: req.logger
        )

        do {
            let outcome = try await service.scan(
                server: conn.plexServer, token: conn.plexToken,
                effectiveType: effectiveType, item: item, targets: targets
            )
            let taskDTOs = outcome.tasks.map { t in
                PlexTaskDTO(
                    taskId: t.taskId, type: t.type.rawValue, displayName: t.displayName,
                    filePath: t.filePath, ratingKey: t.ratingKey, sectionId: t.sectionId,
                    isUHD: t.isUHD
                )
            }
            return PlexScanResponse(
                tasks: taskDTOs, assetFolder: outcome.assetFolder,
                warnings: targetWarnings + outcome.warnings,
                plexMatches: outcome.matches
            )
        } catch let error as PlexUpdateService.PlexUpdateError {
            throw Abort(.unprocessableEntity, reason: error.description)
        }
    }

    // MARK: - Upload

    @Sendable
    func upload(req: Request) async throws -> PlexUploadResponse {
        let state = try req.appStateOrAbort()
        let body = try req.content.decode(PlexUploadRequest.self)

        guard !body.tasks.isEmpty else {
            throw Abort(.badRequest, reason: "No tasks selected for upload.")
        }

        // Rebuild candidate tasks from the DTOs. The asset type string must map
        // back to a known AssetType; reject anything unrecognised.
        var candidates: [PlexUpdateService.CandidateTask] = []
        for dto in body.tasks {
            guard let type = AssetType(rawValue: dto.type) else {
                throw Abort(.badRequest, reason: "Unknown asset type '\(dto.type)'.")
            }
            candidates.append(PlexUpdateService.CandidateTask(
                taskId: dto.taskId, type: type, displayName: dto.displayName,
                filePath: dto.filePath, ratingKey: dto.ratingKey, sectionId: dto.sectionId,
                isUHD: dto.isUHD ?? false
            ))
        }

        let service = PlexUpdateService(
            plex: state.plex, assetRoot: state.config.assetPath, logger: req.logger
        )
        let conn = await state.connection()
        try conn.requirePlex()
        let outcome = await service.upload(
            server: conn.plexServer, token: conn.plexToken, tasks: candidates
        )

        let resultDTOs = outcome.results.map {
            PlexUploadResultDTO(taskId: $0.taskId, displayName: $0.displayName,
                                success: $0.success, error: $0.error)
        }
        let completed = resultDTOs.filter { $0.success }.count
        let failed = resultDTOs.count - completed

        return PlexUploadResponse(
            results: resultDTOs, overlayRemoved: outcome.overlayRemoved,
            completed: completed, failed: failed
        )
    }

    // MARK: - Helpers

    /// Disambiguates a collection into movie/tv. Returns the effective type and
    /// whether the original was a collection (kept for clarity / future use).
    private func resolveEffectiveType(
        mediaType: String, collectionKind: String?
    ) throws -> (MediaType, Bool) {
        guard let mt = MediaType(rawValue: mediaType) else {
            throw Abort(.badRequest, reason: "Invalid mediaType.")
        }
        switch mt {
        case .tv:    return (.tv, false)
        case .movie: return (.movie, false)
        case .collection:
            switch collectionKind?.lowercased() {
            case "series": return (.tv, true)
            // TMDB collections are movie collections: default to movie.
            default:       return (.movie, true)
            }
        }
    }

    /// Builds the library targets (standard + optional 4K) from the persisted
    /// mappings. An unmapped library is skipped with a warning rather than
    /// failing the whole scan (so "Always update 4K library" is harmless when
    /// no 4K library is configured); it is an error only when none is usable.
    private func resolveTargets(
        state: AppState, effectiveType: MediaType, uhd: Bool
    ) async throws -> ([PlexUpdateService.LibraryTarget], [String]) {
        let standard = await state.configStore.mapping(for: effectiveType, uhd: false)
        var targets: [PlexUpdateService.LibraryTarget] = []
        var missing: [String] = []

        if !standard.sectionId.isEmpty {
            targets.append(.init(sectionId: standard.sectionId, isUHD: false))
        } else {
            missing.append(effectiveType == .tv ? "Shows" : "Movies")
        }

        if uhd {
            let uhdMapping = await state.configStore.mapping(for: effectiveType, uhd: true)
            if !uhdMapping.sectionId.isEmpty {
                targets.append(.init(sectionId: uhdMapping.sectionId, isUHD: true))
            } else {
                missing.append(effectiveType == .tv ? "Shows 4K" : "Movies 4K")
            }
        }

        guard !targets.isEmpty else {
            let word = missing.count == 1 ? "library" : "libraries"
            throw Abort(.unprocessableEntity, reason:
                "Plex \(word) not configured: \(missing.joined(separator: ", ")). Set them in Settings.")
        }
        let warnings = missing.map { "\($0) library is not configured in Settings; skipped." }
        return (targets, warnings)
    }
}
