import Foundation
import Observation
import PebbleProtocol

/// Everything the app remembers. The login itself lives in the web view.
@MainActor @Observable
final class Preferences {
    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored let deviceID: String

    var address: PebbleAddress? { didSet { store.set(address?.url.absoluteString, forKey: "address") } }
    /// Off until switched on by the person.
    var computerUse: Bool { didSet { store.set(computerUse, forKey: "computerUse") } }
    var allowedApps: [AppInfo] { didSet { save(allowedApps, "allowedApps") } }
    var blockedApps: [AppInfo] { didSet { save(blockedApps, "blockedApps") } }
    /// Kept over a restart: Stop holds until it is undone here.
    var stoppedChats: [ChatSession] { didSet { save(stoppedChats, "stoppedChats") } }

    init(store: UserDefaults = .standard) {
        self.store = store
        if let id = store.string(forKey: "deviceID") {
            deviceID = id
        } else {
            deviceID = UUID().uuidString.lowercased()
            store.set(deviceID, forKey: "deviceID")
        }
        address = store.string(forKey: "address").flatMap(PebbleAddress.init)
        computerUse = store.bool(forKey: "computerUse")
        allowedApps = Self.load(store, "allowedApps")
        blockedApps = Self.load(store, "blockedApps")
        stoppedChats = Self.load(store, "stoppedChats")
    }

    /// Our own window shows the approvals, so no agent may ever use it.
    static let ownBundleID = "io.github.rinrin32.pebble"

    var controlSettings: ControlSettings {
        ControlSettings(
            enabled: computerUse, allowed: Set(allowedApps.map(\.bundleID)),
            blocked: Set(blockedApps.map(\.bundleID) + [Self.ownBundleID]),
            stoppedChats: Set(stoppedChats.map(\.id)), pebbleOrigin: address?.originText)
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        store.set(try? JSONEncoder().encode(value), forKey: key)
    }

    private static func load<T: Decodable>(_ store: UserDefaults, _ key: String) -> [T] {
        store.data(forKey: key).flatMap { try? JSONDecoder().decode([T].self, from: $0) } ?? []
    }
}
