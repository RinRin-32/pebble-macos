import Foundation
import PebbleProtocol

/// Keeps agents out of pebble's own page, where they could approve themselves.
enum PageRule {
    /// `pages`: the addresses of all web pages found in the window, nil where
    /// one could not be read. Hosts are compared, not ports or schemes: login
    /// cookies are shared between those too.
    static func check(pages: [URL?], isBrowser: Bool, pebble: String?) throws {
        let host = pebble.flatMap(URL.init(string:)).flatMap(host)
        if let host, pages.contains(where: { $0.flatMap(Self.host) == host }) {
            throw DeviceError(.blocked, "This window shows pebble. An agent can never use it.")
        }
        if isBrowser, host == nil || pages.isEmpty || pages.contains(nil) {
            throw DeviceError(.blocked, "The address of this browser page cannot be read, so it is not used.")
        }
    }

    private static func host(_ url: URL) -> String? {
        // blob:https://host/… holds the real address inside.
        if url.scheme == "blob" || url.scheme == "view-source" {
            return URL(string: String(url.absoluteString.drop { $0 != ":" }.dropFirst())).flatMap(host)
        }
        guard var host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        return ["127.0.0.1", "::1", "[::1]"].contains(host) ? "localhost" : host
    }
}
