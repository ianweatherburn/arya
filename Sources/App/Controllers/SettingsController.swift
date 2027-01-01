//
//  SettingsController.swift
//  Arya
//
//  GET  /api/settings            — current preferences + cache knobs
//  PUT  /api/settings            — update preferences + cache knobs
//  GET  /api/settings/libraries  — current Plex library mappings
//  PUT  /api/settings/libraries  — update Plex library mappings
//  GET  /api/history             — search history
//  DELETE /api/history           — clear history
//  DELETE /api/history/:id       — remove one history item
//

import Vapor

struct SettingsController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        routes.get("settings", use: getSettings)
        routes.put("settings", use: putSettings)
        routes.get("settings", "libraries", use: getLibraries)
        routes.put("settings", "libraries", use: putLibraries)

        routes.get("history", use: getHistory)
        routes.delete("history", use: clearHistory)
        routes.delete("history", ":id", use: deleteHistoryItem)
    }

    // MARK: - Settings

    @Sendable
    func getSettings(req: Request) async throws -> SettingsDTO {
        let state = try req.appStateOrAbort()
        let prefs = await state.configStore.preferences()
        let cache = await state.configStore.cacheSettings()
        return SettingsDTO(
            showTMDBID: prefs.showTMDBID,
            plexShowAssetPreview: prefs.plexShowAssetPreview,
            gridSize: prefs.gridSize,
            alwaysUpdate4K: prefs.alwaysUpdate4K,
            overwriteExistingDownloads: prefs.overwriteExistingDownloads,
            showFirstResultLocalAssets: prefs.showFirstResultLocalAssets,
            mediuxEnabled: prefs.mediuxEnabled,
            mediuxLanguages: prefs.mediuxLanguages,
            tmdbEnabled: prefs.tmdbEnabled,
            tpdbEnabled: prefs.tpdbEnabled,
            tpdbScrapeEnabled: prefs.tpdbScrapeEnabled,
            tpdbZipEnabled: prefs.tpdbZipEnabled,
            gridSortTV: prefs.gridSortTV,
            gridSortMovie: prefs.gridSortMovie,
            gridSortCollection: prefs.gridSortCollection,
            gridRefreshMinutes: prefs.gridRefreshMinutes,
            pumURL: prefs.pumURL,
            scanTitlePause: prefs.scanTitlePause,
            scanImagePause: prefs.scanImagePause,
            combineServerUpdates: prefs.combineServerUpdates,
            phoneSource: prefs.phoneSource,
            maxHistoryItems: cache.maxHistoryItems,
            maxCachedItems: cache.maxCachedItems,
            cacheMultiplier: cache.cacheMultiplier
        )
    }

    @Sendable
    func putSettings(req: Request) async throws -> SettingsDTO {
        let state = try req.appStateOrAbort()
        let body = try req.content.decode(SettingsDTO.self)

        let current = await state.configStore.preferences()
        let updated = Preferences(
            showTMDBID: body.showTMDBID,
            plexShowAssetPreview: body.plexShowAssetPreview,
            gridSize: body.gridSize,
            overwriteExistingDownloads: body.overwriteExistingDownloads ?? current.overwriteExistingDownloads,
            alwaysUpdate4K: body.alwaysUpdate4K ?? current.alwaysUpdate4K,
            showFirstResultLocalAssets: body.showFirstResultLocalAssets ?? current.showFirstResultLocalAssets,
            mediuxEnabled: body.mediuxEnabled ?? current.mediuxEnabled,
            mediuxLanguages: Self.cleanLanguages(body.mediuxLanguages) ?? current.mediuxLanguages,
            tmdbEnabled: body.tmdbEnabled ?? current.tmdbEnabled,
            tpdbEnabled: body.tpdbEnabled ?? current.tpdbEnabled,
            tpdbScrapeEnabled: body.tpdbScrapeEnabled ?? current.tpdbScrapeEnabled,
            tpdbZipEnabled: body.tpdbZipEnabled ?? current.tpdbZipEnabled,
            gridSortTV: Self.gridSort(body.gridSortTV, allowEpisode: true) ?? current.gridSortTV,
            gridSortMovie: Self.gridSort(body.gridSortMovie, allowEpisode: false) ?? current.gridSortMovie,
            gridSortCollection: Self.gridSort(body.gridSortCollection, allowEpisode: false) ?? current.gridSortCollection,
            gridRefreshMinutes: body.gridRefreshMinutes.map {
                min(max($0, Preferences.gridRefreshMinutesRange.lowerBound), Preferences.gridRefreshMinutesRange.upperBound)
            } ?? current.gridRefreshMinutes,
            pumURL: try Self.pumURL(body.pumURL) ?? current.pumURL,
            scanTitlePause: body.scanTitlePause?.clamped(to: Preferences.scanTitlePauseRange) ?? current.scanTitlePause,
            scanImagePause: body.scanImagePause?.clamped(to: Preferences.scanImagePauseRange) ?? current.scanImagePause,
            combineServerUpdates: body.combineServerUpdates ?? current.combineServerUpdates,
            phoneSource: body.phoneSource.flatMap { Preferences.phoneSources.contains($0) ? $0 : nil } ?? current.phoneSource
        )
        // The app needs at least one artwork source to be useful.
        if updated.tpdbEnabled && !updated.tpdbScrapeEnabled && !updated.tpdbZipEnabled {
            throw Abort(.badRequest, reason: "ThePosterDB needs \"Read ThePosterDB's website\" or \"Import ThePosterDB ZIP files\" on. Turn one on, or turn ThePosterDB off.")
        }
        guard updated.hasArtworkSource else {
            throw Abort(.badRequest, reason: "Keep at least one artwork source on: TMDB, Mediux or ThePosterDB.")
        }
        try await state.configStore.updatePreferences(updated)
        state.mediux.setEnabled(updated.mediuxEnabled)
        state.tpdb.setFlags(enabled: updated.tpdbEnabled, scrape: updated.tpdbScrapeEnabled, zip: updated.tpdbZipEnabled)

        // Clamp cache values to sane minimums to avoid a zero-capacity cache.
        let newCache = CacheSettings(
            maxHistoryItems: max(1, body.maxHistoryItems),
            maxCachedItems: max(1, body.maxCachedItems),
            cacheMultiplier: max(1, body.cacheMultiplier)
        )
        try await state.configStore.updateCacheSettings(newCache)

        // Apply the new cache sizing to the live caches immediately.
        await state.tmdb.updateCacheCapacity(
            newCache.maxCachedItems, thumbnailMultiplier: newCache.cacheMultiplier
        )
        await state.mediux.updateCacheCapacity(newCache.maxCachedItems)

        return try await getSettings(req: req)
    }

    /// An http(s) address without a trailing slash, "" to clear, or nil
    /// when the request left it out.
    private static func pumURL(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        var url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while url.hasSuffix("/") { url.removeLast() }
        if url.isEmpty { return "" }
        guard let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https", parsed.host != nil else {
            throw Abort(.badRequest, reason: "Plex Unavailable Manager URL must start with http:// or https://")
        }
        return url
    }

    /// A known grid order, or nil to keep the current one. "Last episode
    /// added" only applies to shows.
    private static func gridSort(_ raw: String?, allowEpisode: Bool) -> String? {
        guard let raw, Preferences.gridSorts.contains(raw) else { return nil }
        if !allowEpisode && raw.hasPrefix("episode-") { return nil }
        return raw
    }

    /// Lower-cased, de-duplicated two-letter codes ("xx" = textless), at
    /// most 20. nil when the request left the list out.
    private static func cleanLanguages(_ raw: [String]?) -> [String]? {
        guard let raw else { return nil }
        var seen = Set<String>()
        var out: [String] = []
        for code in raw {
            let c = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard c.count == 2, c.allSatisfy({ $0.isASCII && $0.isLetter }), !seen.contains(c) else { continue }
            seen.insert(c)
            out.append(c)
        }
        return Array(out.prefix(20))
    }

    // MARK: - Library mappings

    @Sendable
    func getLibraries(req: Request) async throws -> LibraryMappingsDTO {
        let state = try req.appStateOrAbort()
        let mappings = await state.configStore.plexLibraries()
        return LibraryMappingsDTO(from: mappings)
    }

    @Sendable
    func putLibraries(req: Request) async throws -> LibraryMappingsDTO {
        let state = try req.appStateOrAbort()
        let body = try req.content.decode(LibraryMappingsDTO.self)
        try await state.configStore.updatePlexLibraries(body.model)
        return try await getLibraries(req: req)
    }

    // MARK: - History

    @Sendable
    func getHistory(req: Request) async throws -> [HistoryItemDTO] {
        let state = try req.appStateOrAbort()
        let history = await state.configStore.searchHistory()
        return history.map(HistoryItemDTO.init)
    }

    @Sendable
    func clearHistory(req: Request) async throws -> HTTPStatus {
        let state = try req.appStateOrAbort()
        try await state.configStore.clearSearchHistory()
        return .noContent
    }

    @Sendable
    func deleteHistoryItem(req: Request) async throws -> HTTPStatus {
        let state = try req.appStateOrAbort()
        guard let idString = req.parameters.get("id"),
              let id = UUID(uuidString: idString) else {
            throw Abort(.badRequest, reason: "Invalid history id.")
        }
        try await state.configStore.removeFromHistory(id: id)
        return .noContent
    }
}
