import Foundation

/// Where a navigation of the pebble window goes. Pebble stays in the window,
/// links to other sites open in the default browser.
struct NavigationPolicy {
    enum Decision: Equatable { case allow, openInBrowser, cancel }

    let address: PebbleAddress
    /// Login and "Connect to…" pages of another site have to stay in the
    /// window, because they come back to pebble with its cookie. Pebble starts
    /// them from these paths; it ends when pebble is shown again.
    private(set) var isSigningIn = false
    private static let signInPaths = ["/v1/api/auth/oidc/authorize", "/v1/api/mcp/oauth/start"]

    init(address: PebbleAddress) { self.address = address }

    /// `url` is asked for in the main frame, or in a frame inside the page.
    mutating func decide(_ url: URL?, mainFrame: Bool, clicked: Bool) -> Decision {
        guard let url, let scheme = url.scheme?.lowercased() else { return .cancel }
        if address.contains(url) {
            if mainFrame { isSigningIn = Self.signInPaths.contains(url.path()) }
            return .allow
        }
        switch scheme {
        case "about": return .allow
        case "blob": return blobIsOurs(url) ? .allow : .cancel
        case "https", "http":
            if !mainFrame { return .allow }
            if isSigningIn { return scheme == "https" ? .allow : .cancel }
            return .openInBrowser
        case "mailto": return clicked ? .openInBrowser : .cancel
        default: return .cancel
        }
    }

    private func blobIsOurs(_ url: URL) -> Bool {
        address.contains(URL(string: String(url.absoluteString.dropFirst("blob:".count))))
    }
}
