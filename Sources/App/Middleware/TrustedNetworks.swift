//
//  TrustedNetworks.swift
//  Arya
//
//  Optional password-free access for browsers on the home LAN.
//
//  When TRUSTED_NETWORKS is set, a request is let through without the login
//  cookie only if ALL of the following hold:
//
//    1. The TCP peer address (the socket, never X-Forwarded-For) is an IPv4
//       address inside one of the configured networks.
//    2. That address is not excluded. The first host of every trusted network
//       (normally the router, e.g. 192.168.1.1) is always excluded, because
//       many routers relay port-forwarded internet traffic so that it appears
//       to come from the router itself. TRUSTED_NETWORKS_EXCLUDE adds more,
//       e.g. the server's own LAN IP so host-networked containers on the same
//       machine get no free pass.
//    3. The Host header is an IP literal or one of TRUSTED_HOSTNAMES. This
//       blocks DNS rebinding, where a malicious website points its own domain
//       at a LAN address to reach local services from your browser.
//
//  Anything that fails these checks falls back to the normal password login,
//  so a mistake here fails closed.
//
//  Why there is no "auto" mode: the app runs on a Docker bridge network, so
//  the routing table visible inside the container describes Docker's private
//  172.x network, not the LAN. Auto-detecting from it would trust exactly the
//  wrong network. The LAN must therefore be listed explicitly. As a guard, any
//  configured network that overlaps the container's own networks is rejected
//  at startup.
//

import Vapor
import Foundation

// MARK: - IPv4 primitives

struct IPv4CIDR: Sendable, Hashable, CustomStringConvertible {
    let network: UInt32
    let prefix: Int

    var mask: UInt32 { prefix == 0 ? 0 : UInt32.max << UInt32(32 - prefix) }

    func contains(_ address: UInt32) -> Bool {
        (address & mask) == network
    }

    func overlaps(_ other: IPv4CIDR) -> Bool {
        contains(other.network) || other.contains(network)
    }

    var description: String { "\(IPv4.format(network))/\(prefix)" }

    /// Parses "a.b.c.d/n" or a bare "a.b.c.d" (treated as /32). Host bits must
    /// be zero so that a typo such as 192.168.1.5/24 is reported rather than
    /// silently widened.
    static func parse(_ text: String) throws -> IPv4CIDR {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let pieces = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard pieces.count == 1 || pieces.count == 2 else {
            throw TrustedNetworkError.invalidNetwork(trimmed, "expected a.b.c.d/nn")
        }
        guard let address = IPv4.parse(pieces[0]) else {
            throw TrustedNetworkError.invalidNetwork(trimmed, "not an IPv4 address (IPv6 is not supported)")
        }
        var prefix = 32
        if pieces.count == 2 {
            guard let p = Int(pieces[1]), (0...32).contains(p), !pieces[1].hasPrefix("+") else {
                throw TrustedNetworkError.invalidNetwork(trimmed, "prefix length must be 0-32")
            }
            prefix = p
        }
        let cidr = IPv4CIDR(network: address & (prefix == 0 ? 0 : UInt32.max << UInt32(32 - prefix)),
                            prefix: prefix)
        guard cidr.network == address else {
            throw TrustedNetworkError.invalidNetwork(
                trimmed, "host bits are set; did you mean \(cidr)?")
        }
        return cidr
    }
}

enum IPv4 {
    /// Strict dotted-quad parser: exactly four decimal octets, no signs, no
    /// leading zeros (which some resolvers read as octal).
    static func parse(_ text: String) -> UInt32? {
        let octets = text.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return nil }
        var value: UInt32 = 0
        for octet in octets {
            guard !octet.isEmpty, octet.count <= 3,
                  octet.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  !(octet.count > 1 && octet.hasPrefix("0")),
                  let n = UInt32(octet), n <= 255 else { return nil }
            value = (value << 8) | n
        }
        return value
    }

    static func format(_ value: UInt32) -> String {
        "\(value >> 24 & 0xFF).\(value >> 16 & 0xFF).\(value >> 8 & 0xFF).\(value & 0xFF)"
    }

    /// The private (RFC 1918) ranges. Trusted networks must sit inside one of
    /// these. This keeps public ranges and 100.64.0.0/10 (carrier-grade NAT,
    /// also used by Tailscale) out.
    static let privateRanges: [IPv4CIDR] = [
        IPv4CIDR(network: 0x0A00_0000, prefix: 8),   // 10.0.0.0/8
        IPv4CIDR(network: 0xAC10_0000, prefix: 12),  // 172.16.0.0/12
        IPv4CIDR(network: 0xC0A8_0000, prefix: 16)   // 192.168.0.0/16
    ]
}

// MARK: - Policy

enum TrustedNetworkError: Error, CustomStringConvertible {
    case invalidNetwork(String, String)
    case invalidExclusion(String)
    case notPrivate(IPv4CIDR)
    case tooBroad(IPv4CIDR)
    case overlapsContainer(IPv4CIDR, IPv4CIDR)
    case autoUnsupported

    var description: String {
        switch self {
        case .invalidNetwork(let text, let why):
            return "TRUSTED_NETWORKS: '\(text)' is invalid (\(why))."
        case .invalidExclusion(let text):
            return "TRUSTED_NETWORKS_EXCLUDE: '\(text)' is not an IPv4 address."
        case .notPrivate(let cidr):
            return "TRUSTED_NETWORKS: \(cidr) is not inside a private range (10/8, 172.16/12, 192.168/16)."
        case .tooBroad(let cidr):
            return "TRUSTED_NETWORKS: \(cidr) is too broad; use a /16 or narrower (e.g. 192.168.1.0/24)."
        case .overlapsContainer(let cidr, let docker):
            return """
            TRUSTED_NETWORKS: \(cidr) overlaps this container's own Docker network \(docker). \
            That would let other containers in without a password. List your LAN subnet instead.
            """
        case .autoUnsupported:
            return """
            TRUSTED_NETWORKS=auto is not supported here: inside a Docker bridge container the \
            visible routes are Docker's, not your LAN's. Set your LAN subnet explicitly, \
            e.g. TRUSTED_NETWORKS=192.168.1.0/24.
            """
        }
    }
}

struct TrustedNetworkPolicy: Sendable {
    let networks: [IPv4CIDR]
    let excluded: Set<UInt32>
    let hostnames: Set<String>

    /// Builds the policy from the environment. Returns nil when the feature is
    /// off (TRUSTED_NETWORKS unset or empty). Throws on any invalid value so a
    /// misconfiguration is visible at boot rather than silently ignored.
    static func load(containerRoutesPath: String = "/proc/net/route") throws -> TrustedNetworkPolicy? {
        let raw = (Environment.get("TRUSTED_NETWORKS") ?? "").trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { return nil }
        if raw.lowercased() == "auto" { throw TrustedNetworkError.autoUnsupported }

        let containerNets = ContainerRoutes.connectedNetworks(path: containerRoutesPath)
        let networks = try parseNetworks(raw, containerNetworks: containerNets)

        var excluded = Set<UInt32>()
        // The first host of each network: conventionally the router/gateway.
        for net in networks where net.prefix <= 30 {
            excluded.insert(net.network + 1)
        }
        for item in list(Environment.get("TRUSTED_NETWORKS_EXCLUDE")) {
            guard let ip = IPv4.parse(item) else { throw TrustedNetworkError.invalidExclusion(item) }
            excluded.insert(ip)
        }

        let hostnames = Set(list(Environment.get("TRUSTED_HOSTNAMES")).map(normaliseHost))

        return TrustedNetworkPolicy(networks: networks, excluded: excluded, hostnames: hostnames)
    }

    static func parseNetworks(_ raw: String, containerNetworks: [IPv4CIDR]) throws -> [IPv4CIDR] {
        var result: [IPv4CIDR] = []
        for item in list(raw) {
            let cidr = try IPv4CIDR.parse(item)
            guard IPv4.privateRanges.contains(where: { $0.contains(cidr.network) && cidr.prefix >= $0.prefix })
            else { throw TrustedNetworkError.notPrivate(cidr) }
            guard cidr.prefix >= 16 else { throw TrustedNetworkError.tooBroad(cidr) }
            if let clash = containerNetworks.first(where: { $0.overlaps(cidr) }) {
                throw TrustedNetworkError.overlapsContainer(cidr, clash)
            }
            result.append(cidr)
        }
        return result
    }

    // MARK: Evaluation

    enum Decision: Equatable {
        case trusted
        case notInNetwork
        case excludedAddress
        case untrustedHost
        case noPeerAddress
    }

    func evaluate(_ request: Request) -> Decision {
        // remoteAddress is the socket peer. Deliberately NOT req.peerAddress,
        // which honours X-Forwarded-For / Forwarded and is client-controlled.
        guard let ip = Self.peerIPv4(request.remoteAddress?.ipAddress) else { return .noPeerAddress }
        return evaluate(peer: ip, hostHeader: request.headers.first(name: .host))
    }

    func evaluate(peer ip: UInt32, hostHeader: String?) -> Decision {
        guard networks.contains(where: { $0.contains(ip) }) else { return .notInNetwork }
        guard !excluded.contains(ip) else { return .excludedAddress }
        guard hostAllowed(hostHeader) else { return .untrustedHost }
        return .trusted
    }

    func hostAllowed(_ header: String?) -> Bool {
        guard let header, !header.isEmpty else { return false }
        let host = Self.stripPort(header)
        if host.hasPrefix("[") { return true }          // IPv6 literal
        if IPv4.parse(host) != nil { return true }      // IPv4 literal
        return hostnames.contains(Self.normaliseHost(host))
    }

    // MARK: Helpers

    /// Takes the peer's textual IP (SocketAddress.ipAddress). A String rather
    /// than SocketAddress because Vapor does not re-export NIOCore's type name.
    static func peerIPv4(_ ipAddress: String?) -> UInt32? {
        guard var text = ipAddress else { return nil }
        // An IPv4 client on a dual-stack socket shows up as ::ffff:a.b.c.d.
        if text.lowercased().hasPrefix("::ffff:") { text = String(text.dropFirst(7)) }
        return IPv4.parse(text)
    }

    static func stripPort(_ host: String) -> String {
        if host.hasPrefix("[") {
            // [v6]:port -> [v6]
            if let close = host.firstIndex(of: "]") { return String(host[...close]) }
            return host
        }
        if let colon = host.lastIndex(of: ":"), host.filter({ $0 == ":" }).count == 1 {
            return String(host[..<colon])
        }
        return host
    }

    static func normaliseHost(_ host: String) -> String {
        var h = host.lowercased().trimmingCharacters(in: .whitespaces)
        while h.hasSuffix(".") { h.removeLast() }
        return h
    }

    static func list(_ raw: String?) -> [String] {
        (raw ?? "")
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" })
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    var summary: String {
        let nets = networks.map(\.description).joined(separator: ", ")
        let excl = excluded.sorted().map(IPv4.format).joined(separator: ", ")
        let names = hostnames.isEmpty ? "(IP addresses only)" : hostnames.sorted().joined(separator: ", ")
        return "LAN access without password ENABLED for \(nets); excluded: \(excl); accepted hostnames: \(names)"
    }
}

// MARK: - Container routing table

enum ContainerRoutes {
    /// Networks directly connected to this container (non-default routes in
    /// /proc/net/route). Inside a Docker bridge container this is Docker's own
    /// subnet, e.g. 172.18.0.0/16. Returns [] if the file can't be read
    /// (e.g. when running outside Linux during development).
    static func connectedNetworks(path: String) -> [IPv4CIDR] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return parse(text)
    }

    static func parse(_ text: String) -> [IPv4CIDR] {
        var result: [IPv4CIDR] = []
        for line in text.split(separator: "\n").dropFirst() {   // skip header
            let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard cols.count >= 8,
                  let dest = UInt32(cols[1], radix: 16),
                  let mask = UInt32(cols[7], radix: 16) else { continue }
            // The kernel prints these in host byte order of a network-order
            // value, so on little-endian machines the bytes are reversed.
            let d = hostToNetworkNumeric(dest)
            let m = hostToNetworkNumeric(mask)
            guard m != 0 else { continue }                       // default route
            let prefix = m.nonzeroBitCount
            result.append(IPv4CIDR(network: d & m, prefix: prefix))
        }
        return result
    }

    private static func hostToNetworkNumeric(_ v: UInt32) -> UInt32 {
        #if _endian(little)
        return v.byteSwapped
        #else
        return v
        #endif
    }
}

// MARK: - Request-scoped auth mode

enum AuthMode: String, Sendable {
    case password
    case trustedNetwork
}

private struct AuthModeKey: StorageKey {
    typealias Value = AuthMode
}

extension Request {
    var authMode: AuthMode? {
        get { storage[AuthModeKey.self] }
        set { storage[AuthModeKey.self] = newValue }
    }
}
