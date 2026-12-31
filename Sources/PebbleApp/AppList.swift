import Foundation
import PebbleProtocol

/// What a chat may do in an app, see docs/APPROVALS.md. An app that is not in
/// the list is asked about.
enum AppAccess: String, Codable, CaseIterable, Comparable {
    case never, allowed, onItsOwn

    /// `never`, then asking, then the two that allow.
    static func rank(_ access: AppAccess?) -> Int {
        switch access {
        case .never: 0
        case nil: 1
        case .allowed: 2
        case .onItsOwn: 3
        }
    }
    static func < (a: AppAccess, b: AppAccess) -> Bool { rank(a) < rank(b) }
}

struct AppEntry: Codable, Equatable, Identifiable {
    var app: AppInfo
    var access: AppAccess
    /// Who signed it when it was allowed, from `AppSigner`.
    var signer: String?
    var lastUsed: Date?
    var id: String { app.bundleID }
}

/// An app on this Mac that can be added.
struct InstalledApp: Equatable, Identifiable {
    var app: AppInfo
    var url: URL
    /// Why it can never be used.
    var refusal: String?
    var id: String { app.bundleID }

    static let folders = [
        URL(filePath: "/Applications"), URL(filePath: "/System/Applications"),
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications"),
    ]

    /// Apps in the folders and in folders directly inside them, by name.
    static func all(in folders: [URL] = folders, refusal: (AppInfo) -> String?) -> [InstalledApp] {
        func contents(_ folder: URL) -> [URL] {
            (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        }
        var found: [String: InstalledApp] = [:]
        for item in folders.flatMap(contents) {
            for url in item.pathExtension == "app" ? [item] : contents(item).filter({ $0.pathExtension == "app" }) {
                guard let id = Bundle(url: url)?.bundleIdentifier, found[id] == nil else { continue }
                let name = FileManager.default.displayName(atPath: url.path)
                let app = AppInfo(bundleID: id, name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name)
                found[id] = InstalledApp(app: app, url: url, refusal: refusal(app))
            }
        }
        return found.values.sorted { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }
    }
}
