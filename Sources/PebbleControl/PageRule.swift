import Foundation
import PebbleProtocol

/// Keeps agents out of pebble's own page, where they could approve themselves.
/// Browsers are blocked as a whole; this is for web pages inside other apps.
enum PageRule {
    /// `pages`: the addresses of all web pages in the window, nil where one
    /// could not be read. `complete`: whether all of the window was searched.
    /// Hosts are compared, not ports or schemes: login cookies are shared
    /// between those too.
    static func check(pages: [URL?], complete: Bool, pebble: String?) throws {
        guard complete else {
            throw DeviceError(.blocked, "Pebble could not check this whole window for web pages, so it is not used.")
        }
        if pages.isEmpty { return }
        guard let host = pebble.flatMap(URL.init(string:)).flatMap(host), !pages.contains(nil) else {
            throw DeviceError(.blocked, "The address of a web page in this window cannot be read, so it is not used.")
        }
        if pages.contains(where: { $0.flatMap(Self.host) == host }) {
            throw DeviceError(.blocked, "This window shows pebble. An agent can never use it.")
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

/// Browsers reach pebble in too many ways: developer tools, internal pages,
/// frames, web apps. Agents have pebble's own sandboxed browser instead.
enum Browsers {
    static let known = [
        "com.apple.safari", "com.google.chrome", "org.chromium.", "org.mozilla.", "app.zen-browser.",
        "com.microsoft.edgemac", "com.brave.browser", "company.thebrowser.", "com.operasoftware.", "com.vivaldi.",
        "com.duckduckgo.macos", "com.kagi.", "org.torproject.", "ai.perplexity.", "com.openai.atlas",
    ]

    /// `handlers`: the apps that open web links on this Mac. A web page saved
    /// as an app has the id of its browser, then `.app.`.
    static func contains(_ bundleID: String, handlers: Set<String>) -> Bool {
        let id = bundleID.lowercased()
        return known.contains { id.hasPrefix($0) }
            || handlers.contains { id == $0.lowercased() || id.hasPrefix($0.lowercased() + ".app.") }
    }
}
