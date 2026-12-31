import AppKit
import PebbleControl
import PebbleProtocol

@MainActor
enum AppLookup {
    static func installed(_ bundleID: String) -> AppInfo? {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        guard let app = url.flatMap(InstalledApp.info), app.bundleID.lowercased() == bundleID.lowercased() else {
            return nil
        }
        return app
    }

    static func icon(_ bundleID: String) -> NSImage {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return NSWorkspace.shared.icon(for: .applicationBundle)
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    private static let desktop = MacDesktop()
    static func isBrowser(_ bundleID: String) -> Bool { desktop.isBrowser(bundleID) }

    static func signer(_ bundleID: String) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).flatMap(AppSigner.of)
    }
}
