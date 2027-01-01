//
//  Auth.swift
//  Arya
//
//  Single-password authentication using a self-contained, signed cookie.
//
//  Rather than server-side sessions (which are lost on container restart and
//  would need a database to persist), a successful login issues an HTTP-only
//  cookie containing an expiry timestamp and an HMAC-SHA256 signature. The
//  signing key is derived from APP_PASSWORD, which is stable across restarts,
//  so the login survives `docker compose up`. The middleware verifies the
//  signature and checks the expiry on each request — no stored state.
//
//  The cookie is valid for 30 days. Because the deployment is HTTP on a
//  trusted LAN, the cookie is not marked Secure (that would require HTTPS).
//
//  Optionally, browsers on the home LAN can skip the login entirely; see
//  TrustedNetworks.swift. A valid cookie is always checked first.
//

import Vapor
import Foundation

enum AuthConfig {
    static let cookieName = "arya-auth"
    static let validityDays = 30
    static var validitySeconds: Double { Double(validityDays) * 24 * 60 * 60 }
}

// MARK: - Token signing / verification

enum AuthToken {
    /// Builds a signed token of the form "<expiryEpoch>.<hexHMAC>".
    static func make(password: String, now: Date = Date()) -> String {
        let expiry = Int(now.addingTimeInterval(AuthConfig.validitySeconds).timeIntervalSince1970)
        let payload = String(expiry)
        let sig = sign(payload: payload, password: password)
        return "\(payload).\(sig)"
    }

    /// Verifies signature and expiry. Returns true only if both pass.
    static func verify(_ token: String, password: String, now: Date = Date()) -> Bool {
        let parts = token.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return false }
        let payload = parts[0]
        let providedSig = parts[1]

        let expectedSig = sign(payload: payload, password: password)
        // Constant-time comparison of the signatures.
        guard constantTimeEquals(providedSig, expectedSig) else { return false }

        guard let expiryEpoch = Double(payload) else { return false }
        return now.timeIntervalSince1970 < expiryEpoch
    }

    private static func sign(payload: String, password: String) -> String {
        let key = SymmetricKey(data: Data(password.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(payload.utf8), using: key)
        return Data(mac).map { String(format: "%02x", $0) }.joined()
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count { diff |= aBytes[i] ^ bBytes[i] }
        return diff == 0
    }
}

// MARK: - Authentication decision

enum Authenticator {
    /// Decides how (if at all) a request is authenticated. A valid login
    /// cookie always wins; otherwise the optional trusted-LAN policy is tried.
    static func mode(for request: Request) -> AuthMode? {
        guard let state = try? request.application.requireAppState() else { return nil }
        let password = state.config.appPassword
        let token = request.cookies[AuthConfig.cookieName]?.string ?? ""
        if !password.isEmpty && AuthToken.verify(token, password: password) {
            return .password
        }
        if let policy = state.config.trustedNetworks, policy.evaluate(request) == .trusted {
            return .trustedNetwork
        }
        return nil
    }
}

// MARK: - Login rate limit

/// Limits password attempts per client address: at most `maxAttempts` within
/// `window`, then 429 until the oldest one expires. A successful login clears
/// the count. The address is the socket peer, never X-Forwarded-For. Kept in
/// memory only, so a restart clears it. Existing logins are not affected.
actor LoginLimiter {
    static let maxAttempts = 10
    static let window: TimeInterval = 15 * 60

    private var attempts: [String: [Date]] = [:]

    /// Counts an attempt and returns nil, or returns the seconds to wait if
    /// the address is over the limit. Counting before the password is checked
    /// means parallel requests cannot slip past the limit.
    func begin(_ address: String, now: Date = Date()) -> Int? {
        let cutoff = now.addingTimeInterval(-Self.window)
        attempts = attempts.compactMapValues { times in
            let recent = times.filter { $0 > cutoff }
            return recent.isEmpty ? nil : recent
        }
        let recent = attempts[address] ?? []
        if recent.count >= Self.maxAttempts, let oldest = recent.first {
            return max(1, Int(oldest.timeIntervalSince(cutoff).rounded(.up)))
        }
        attempts[address] = recent + [now]
        return nil
    }

    func succeeded(_ address: String) {
        attempts[address] = nil
    }
}

// MARK: - Middleware

struct PasswordProtectedMiddleware: AsyncMiddleware {
    func respond(
        to request: Request,
        chainingTo next: AsyncResponder
    ) async throws -> Response {
        if let mode = Authenticator.mode(for: request) {
            request.authMode = mode
            return try await next.respond(to: request)
        }

        if request.url.path.hasPrefix("/api/") {
            throw Abort(.unauthorized, reason: "Authentication required.")
        }
        return request.redirect(to: "/login")
    }
}

// MARK: - Cross-site request guard

/// Rejects state-changing API calls that a third-party web page could forge.
///
/// With password login the SameSite=Lax cookie already stops cross-site
/// POSTs, but trusted-LAN access has no cookie, so a malicious page open in a
/// LAN browser could otherwise submit a plain HTML form to the API. Two
/// independent checks close that:
///
///   1. A custom header (X-Requested-With) is required. A cross-origin page
///      can only add custom headers via a CORS preflight, which this server
///      never approves, and HTML forms cannot add headers at all.
///   2. If the browser sends an Origin header, its host must match the Host
///      header.
///
/// v1.4: the custom header alone proved too brittle (Safari requests reached
/// the server without it), so a request now proves it is same-origin by ANY
/// one of: X-Requested-With, a JSON Content-Type (also preflight-only for a
/// cross-origin page; HTML forms cannot send it), or Sec-Fetch-Site:
/// same-origin. Sec-Fetch-Site of cross-site/same-site is always rejected,
/// so another app on this server (a different port is "same-site") cannot
/// forge requests either.
///
/// GET/HEAD requests are read-only and pass through: thumbnails are loaded by
/// <img> tags, which cannot carry custom headers.
struct CrossSiteGuardMiddleware: AsyncMiddleware {
    static let headerName = "X-Requested-With"
    static let headerValue = "Arya"

    func respond(
        to request: Request,
        chainingTo next: AsyncResponder
    ) async throws -> Response {
        switch request.method {
        case .GET, .HEAD, .OPTIONS:
            return try await next.respond(to: request)
        default:
            break
        }

        let fetchSite = request.headers.first(name: "Sec-Fetch-Site")?.lowercased()
        if fetchSite == "cross-site" || fetchSite == "same-site" {
            throw Abort(.forbidden, reason: "Cross-origin request rejected.")
        }

        let hasCustomHeader = request.headers.first(name: Self.headerName) == Self.headerValue
        let isJSON = request.headers.contentType?.subType.lowercased() == "json"
        let isSameOrigin = fetchSite == "same-origin"
        guard hasCustomHeader || isJSON || isSameOrigin else {
            request.logger.warning("Cross-site guard rejected request; headers received: \(request.headers.map { $0.name }.joined(separator: ", "))")
            throw Abort(.forbidden, reason: "Request rejected by cross-site protection.")
        }

        if let origin = request.headers.first(name: .origin), origin != "null" {
            let originHost = URLComponents(string: origin).map { c -> String in
                let host = c.host ?? ""
                return c.port.map { "\(host):\($0)" } ?? host
            } ?? ""
            let host = request.headers.first(name: .host) ?? ""
            guard !originHost.isEmpty, originHost.lowercased() == host.lowercased() else {
                throw Abort(.forbidden, reason: "Cross-origin request rejected.")
            }
        } else if request.headers.first(name: .origin) == "null" {
            throw Abort(.forbidden, reason: "Cross-origin request rejected.")
        }

        return try await next.respond(to: request)
    }
}

// MARK: - Session info

/// GET /api/session: how this browser is signed in. Used by Settings > General and
/// handy for checking what address the server sees for a client.
struct SessionController: RouteCollection {
    struct SessionDTO: Content {
        let mode: String
        let clientAddress: String?
        let trustedNetworks: [String]
    }

    func boot(routes: RoutesBuilder) throws {
        routes.get("session", use: session)
    }

    @Sendable
    func session(req: Request) async throws -> SessionDTO {
        let state = try req.appStateOrAbort()
        return SessionDTO(
            mode: (req.authMode ?? .password).rawValue,
            clientAddress: req.remoteAddress?.ipAddress,
            trustedNetworks: state.config.trustedNetworks?.networks.map(\.description) ?? []
        )
    }
}

// MARK: - Login / Logout Controller

struct AuthController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        routes.get("login", use: loginPage)
        routes.post("login", use: handleLogin)
        routes.post("logout", use: handleLogout)
        routes.get("logout", use: handleLogout)
    }

    private func isAuthenticated(_ req: Request) -> Bool {
        Authenticator.mode(for: req) != nil
    }

    @Sendable
    func loginPage(req: Request) async throws -> Response {
        if isAuthenticated(req) {
            return req.redirect(to: "/")
        }
        let html = Self.loginHTML(error: nil)
        return Response(status: .ok,
                        headers: ["Content-Type": "text/html; charset=utf-8"],
                        body: .init(string: html))
    }

    @Sendable
    func handleLogin(req: Request) async throws -> Response {
        struct LoginForm: Content {
            let password: String
        }

        let state = try req.application.requireAppState()
        let address = req.remoteAddress?.ipAddress ?? "unknown"
        if let wait = await state.loginLimiter.begin(address) {
            req.logger.warning("Login blocked for \(address): too many attempts.")
            let minutes = (wait + 59) / 60
            let html = Self.loginHTML(
                error: "Too many attempts. Try again in \(minutes) minute\(minutes == 1 ? "" : "s").")
            return Response(status: .tooManyRequests,
                            headers: ["Content-Type": "text/html; charset=utf-8", "Retry-After": "\(wait)"],
                            body: .init(string: html))
        }
        let submitted = (try? req.content.decode(LoginForm.self))?.password ?? ""
        let expected = state.config.appPassword

        let matches = !expected.isEmpty
            && submitted.count == expected.count
            && zip(submitted.utf8, expected.utf8).reduce(true) { $0 && ($1.0 == $1.1) }

        guard matches else {
            let html = Self.loginHTML(error: "Incorrect password.")
            return Response(status: .unauthorized,
                            headers: ["Content-Type": "text/html; charset=utf-8"],
                            body: .init(string: html))
        }

        await state.loginLimiter.succeeded(address)
        let response = req.redirect(to: "/")
        let token = AuthToken.make(password: expected)
        response.cookies[AuthConfig.cookieName] = HTTPCookies.Value(
            string: token,
            expires: Date().addingTimeInterval(AuthConfig.validitySeconds),
            maxAge: Int(AuthConfig.validitySeconds),
            isSecure: false,
            isHTTPOnly: true,
            sameSite: .lax
        )
        return response
    }

    @Sendable
    func handleLogout(req: Request) async throws -> Response {
        let response = req.redirect(to: "/login")
        // Expire the cookie immediately.
        response.cookies[AuthConfig.cookieName] = HTTPCookies.Value(
            string: "",
            expires: Date(timeIntervalSince1970: 0),
            maxAge: 0,
            isSecure: false,
            isHTTPOnly: true,
            sameSite: .lax
        )
        return response
    }

    // MARK: - Minimal login page

    static func loginHTML(error: String?) -> String {
        let errorBlock = error.map {
            "<p style=\"color:#c0392b;margin:0 0 1rem;\">\($0)</p>"
        } ?? ""

        return """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <link rel="icon" href="/favicon.svg" type="image/svg+xml">
          <title>Arya — Sign in</title>
          <style>
            body { font-family: -apple-system, system-ui, sans-serif; background:#1e2327;
                   color:#e8e8e8; display:flex; min-height:100vh; align-items:center;
                   justify-content:center; margin:0; }
            .card { background:#2a2f35; padding:2rem; border-radius:12px; width:320px;
                    box-shadow:0 8px 30px rgba(0,0,0,.4); }
            h1 { font-size:1.1rem; margin:0 0 1.25rem; font-weight:600; }
            input[type=password] { width:100%; box-sizing:border-box; padding:.6rem .7rem;
                    border-radius:8px; border:1px solid #444; background:#1e2327;
                    color:#fff; font-size:1rem; }
            button { width:100%; margin-top:1rem; padding:.6rem; border:0; border-radius:8px;
                     background:#3b82f6; color:#fff; font-size:1rem; cursor:pointer; }
            button:hover { background:#2f6fd6; }
          </style>
        </head>
        <body>
          <form class="card" method="POST" action="/login">
            <h1>Arya</h1>
            \(errorBlock)
            <input type="password" name="password" placeholder="Password" autofocus required>
            <button type="submit">Sign in</button>
          </form>
        </body>
        </html>
        """
    }
}
