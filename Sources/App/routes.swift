//
//  routes.swift
//  Arya
//
//  Route registration. Public routes (health, login) are reachable without a
//  session. Everything else is wrapped in PasswordProtectedMiddleware.
//
//  API controllers (search, images, download, plex update, settings) will be
//  added in a later phase; their routes will hang off the `protected` group.
//

import Vapor

func routes(_ app: Application) throws {
    // Public, unauthenticated routes.
    try app.register(collection: HealthController())
    try app.register(collection: AuthController())
    // Silo fetches title cards here during Update Silo. Public on purpose:
    // each URL is a random one-time token valid only while the call runs.
    try app.register(collection: SiloFetchController())

    // Authenticated routes.
    let protected = app.grouped(PasswordProtectedMiddleware())
    try protected.register(collection: HomeController())

    // Authenticated JSON API. State-changing calls must also pass the
    // cross-site guard (custom header + Origin check), which matters most
    // when trusted-LAN access is enabled and there is no cookie.
    let api = protected.grouped("api").grouped(CrossSiteGuardMiddleware())
    try api.register(collection: SessionController())
    try api.register(collection: SearchController())
    try api.register(collection: ImageController())
    try api.register(collection: ThumbnailController())
    try api.register(collection: DownloadController())
    try api.register(collection: PlexController())
    try api.register(collection: LocalAssetsController())
    try api.register(collection: SettingsController())
    try api.register(collection: ConnectionSettingsController())
    try api.register(collection: MediuxController())
    try api.register(collection: TPDbController())
    try api.register(collection: SiloController())
    try api.register(collection: LibraryGridController())
    try api.register(collection: CrossAppController())
    try api.register(collection: TagsController())
    try api.register(collection: LibraryScanController())
}
