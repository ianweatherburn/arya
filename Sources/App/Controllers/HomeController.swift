//
//  HomeController.swift
//  Arya
//
//  Serves the Svelte SPA shell (Public/index.html) at "/", behind auth, so an
//  unauthenticated visitor is redirected to /login before the app loads. The
//  SPA's static asset bundles are served separately by FileMiddleware.
//
//  Also exposes a public health check.
//

import Vapor

struct HomeController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        routes.get(use: index)
    }

    @Sendable
    func index(req: Request) async throws -> Response {
        let indexPath = req.application.directory.publicDirectory + "index.html"

        // If the built SPA is present, serve it. Otherwise fall back to a
        // helpful placeholder so the server is still usable before the first
        // frontend build is copied in.
        if FileManager.default.fileExists(atPath: indexPath) {
            let response = req.fileio.streamFile(at: indexPath)
            // The SPA shell must never be served from the browser's cache
            // without revalidating. It names the content-hashed JS/CSS bundles,
            // so a stale index.html pins the whole app to an old build after a
            // deploy. streamFile still sets an ETag, so an unchanged file costs
            // a 304, not a re-download. The hashed assets themselves are served
            // by FileMiddleware and remain freely cacheable.
            response.headers.replaceOrAdd(name: .cacheControl, value: "no-cache")
            return response
        }

        let html = """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Arya</title></head>
        <body style="font-family:system-ui;background:#1e2327;color:#e8e8e8;padding:2rem;">
        <h1>Arya</h1>
        <p>The server is running and you are signed in, but the front-end build
        was not found in the Public directory. Rebuild the container so the
        Svelte app is bundled in.</p>
        <p><a style="color:#3b82f6" href="/logout">Sign out</a></p>
        </body></html>
        """
        return Response(status: .ok,
                        headers: ["Content-Type": "text/html; charset=utf-8"],
                        body: .init(string: html))
    }
}

// MARK: - Health check (public, no auth)

struct HealthController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        routes.get("health", use: health)
    }

    @Sendable
    func health(req: Request) async throws -> Response {
        Response(status: .ok,
                 headers: ["Content-Type": "application/json"],
                 body: .init(string: #"{"status":"ok"}"#))
    }
}
