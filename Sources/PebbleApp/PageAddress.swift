import Foundation
import PebbleKit

/// What the address means for the web page in the window.
extension PebbleAddress {
    /// Microphone and camera are for pebble's own page, not for a frame in it.
    func mayCapture(scheme: String, host: String, port: Int, mainFrame: Bool) -> Bool {
        mainFrame && contains(scheme: scheme, host: host, port: port)
    }

    /// "pebble" only for pebble's own pages, else the site that is shown. Nil
    /// for a page without a site, like `about:blank`.
    func windowTitle(for url: URL?) -> String? {
        if contains(url) { return "pebble" }
        return url?.host().flatMap { $0.isEmpty ? nil : $0 }
    }
}
