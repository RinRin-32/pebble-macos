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
    /// Stays on this Mac: pebble only learns the answer for an app it asks for.
    var apps: [AppEntry] { didSet { save(apps, "apps") } }
    /// Stop also ends "on its own" from the list, until computer use is
    /// switched on again.
    var ownIsPaused: Bool { didSet { store.set(ownIsPaused, forKey: "ownIsPaused") } }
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
        apps = Self.load(store, "apps")
        ownIsPaused = store.bool(forKey: "ownIsPaused")
        stoppedChats = Self.load(store, "stoppedChats")
    }

    /// Our own window shows the approvals, so no agent may ever use it.
    nonisolated static let ownBundleID = "io.github.rinrin32.pebble"

    func access(_ bundleID: String) -> AppAccess? { apps.first { $0.id == bundleID }?.access }

    var controlSettings: ControlSettings {
        let allowed = apps.filter { $0.access != .never }
        let own = ownIsPaused ? [] : apps.filter { $0.access == .onItsOwn }
        return ControlSettings(
            enabled: computerUse, allowed: Set(allowed.map(\.id)),
            blocked: Set(apps.filter { $0.access == .never }.map(\.id) + [Self.ownBundleID]),
            stoppedChats: Set(stoppedChats.map(\.id)), pebbleOrigin: address?.originText,
            onItsOwnApps: Set(own.map(\.id)),
            signers: Dictionary(allowed.compactMap { e in e.signer.map { (e.id, $0) } }) { a, _ in a })
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        store.set(try? JSONEncoder().encode(value), forKey: key)
    }

    private static func load<T: Decodable>(_ store: UserDefaults, _ key: String) -> [T] {
        store.data(forKey: key).flatMap { try? JSONDecoder().decode([T].self, from: $0) } ?? []
    }
}
