import Foundation

/// Where pebble is. Only `https`, except `localhost` (docs/SAFETY.md, rule 8).
struct PebbleAddress: Equatable, Sendable {
    let url: URL
    private let origin: Origin

    init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let parts = URLComponents(string: text), parts.user == nil, parts.password == nil,
            let url = parts.url, let origin = Origin(url)
        else { return nil }
        guard origin.scheme == "https" || (origin.scheme == "http" && origin.isLocalhost) else { return nil }
        var root = URLComponents()
        root.scheme = origin.scheme
        root.host = parts.host
        root.port = parts.port
        root.path = "/"
        guard let rootURL = root.url else { return nil }
        self.url = rootURL
        self.origin = origin
    }

    var host: String { origin.host }
    var isSecure: Bool { origin.scheme == "https" }

    func contains(_ url: URL?) -> Bool {
        guard let url, let other = Origin(url) else { return false }
        return other == origin
    }

    func contains(scheme: String, host: String, port: Int) -> Bool {
        origin == Origin(scheme: scheme, host: host, port: port == 0 ? nil : port)
    }

    /// Value of the `Origin` header: lowercase, no default port.
    var originText: String { origin.text }

    var deviceSocket: URL {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        parts.scheme = isSecure ? "wss" : "ws"
        parts.path = "/v1/api/devices/connect"
        return parts.url!
    }

    /// Microphone and camera are for pebble's own page, not for a frame in it.
    func mayCapture(scheme: String, host: String, port: Int, mainFrame: Bool) -> Bool {
        mainFrame && contains(scheme: scheme, host: host, port: port)
    }

    /// Whether the login cookie of `cookieHost` may be sent here. Pebble sets
    /// it for its own host only, so nothing but the same host counts.
    func ownsCookie(domain: String, secure: Bool) -> Bool {
        domain.lowercased() == host && (!secure || isSecure)
    }
}

private struct Origin: Equatable {
    let scheme: String
    let host: String
    let port: Int

    init?(_ url: URL) {
        guard let scheme = url.scheme, let host = url.host(percentEncoded: false), !host.isEmpty else { return nil }
        self.init(scheme: scheme, host: host, port: url.port)
    }

    init(scheme: String, host: String, port: Int?) {
        self.scheme = scheme.lowercased()
        self.host = host.lowercased()
        self.port = port ?? (self.scheme == "http" ? 80 : 443)
    }

    var text: String {
        let name = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(scheme)://\(name)" + (port == (scheme == "http" ? 80 : 443) ? "" : ":\(port)")
    }

    var isLocalhost: Bool { ["localhost", "127.0.0.1", "::1"].contains(host) }
}

extension PebbleAddress {
    /// "pebble" only for pebble's own pages, else the site that is shown. Nil
    /// for a page without a site, like `about:blank`.
    func windowTitle(for url: URL?) -> String? {
        if contains(url) { return "pebble" }
        return url?.host().flatMap { $0.isEmpty ? nil : $0 }
    }
}
