import Foundation

/// Where pebble is. Only `https`, except on this device itself (docs/SAFETY.md, rule 9).
public struct PebbleAddress: Equatable, Sendable {
    public enum Problem: Error, Equatable { case empty, notHTTPS, invalid }

    /// The root page, ending in "/".
    public let url: URL
    private let origin: Origin

    public init?(_ text: String) {
        do throws(Problem) { try self.init(checking: text) } catch { return nil }
    }

    /// Tells what is wrong with the text.
    public init(checking text: String) throws(Problem) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { throw .empty }
        if !text.contains("://") { text = "https://" + text }
        guard let parts = URLComponents(string: text), parts.user == nil, parts.password == nil,
            let origin = parts.url.flatMap(Origin.init)
        else { throw .invalid }
        guard origin.scheme == "https" || (origin.scheme == "http" && origin.isThisDevice) else {
            throw origin.scheme == "http" ? .notHTTPS : .invalid
        }
        var root = URLComponents()
        root.scheme = origin.scheme
        root.host = parts.host
        root.port = parts.port
        root.path = "/"
        guard let url = root.url else { throw .invalid }
        self.url = url
        self.origin = origin
    }

    public var host: String { origin.host }
    public var isSecure: Bool { origin.scheme == "https" }

    public func contains(_ url: URL?) -> Bool { url.flatMap(Origin.init) == origin }

    /// `port` 0 is the default port, as in `WKSecurityOrigin`.
    public func contains(scheme: String, host: String, port: Int) -> Bool {
        origin == Origin(scheme: scheme, host: host, port: port == 0 ? nil : port)
    }

    /// Lowercase and without a default port, like the `Origin` header. The same
    /// for every way of writing the same address.
    public var originText: String { origin.text }

    public var deviceSocket: URL {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        parts.scheme = isSecure ? "wss" : "ws"
        parts.path = "/v1/api/devices/connect"
        return parts.url!
    }

    /// Whether the login cookie of this host may be sent here. Pebble sets it
    /// for its own host only, so nothing but the same host counts.
    public func ownsCookie(domain: String, secure: Bool) -> Bool {
        domain.lowercased() == host && (!secure || isSecure)
    }

    /// An address below this one. Each part is one step of the path, whatever is
    /// in it, so an id from a server cannot lead to another route.
    func url(_ path: [String], query: [String: String] = [:]) -> URL? {
        guard !path.contains(where: { ["", ".", ".."].contains($0) || $0.contains("/") }) else { return nil }
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        func escaped(_ text: String) -> String? { text.addingPercentEncoding(withAllowedCharacters: plain) }
        parts.percentEncodedPath = path.compactMap(escaped).reduce("") { $0 + "/" + $1 }
        if !query.isEmpty {
            parts.percentEncodedQueryItems = query.sorted { $0.key < $1.key }
                .map { URLQueryItem(name: escaped($0.key)!, value: escaped($0.value)) }
        }
        return parts.url.flatMap { contains($0) ? $0 : nil }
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

    var isThisDevice: Bool { ["localhost", "127.0.0.1", "::1"].contains(host) }
}
