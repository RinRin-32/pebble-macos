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
    /// Stop was pressed. Holds for every chat, also over a restart, until the
    /// person switches computer use on again.
    var isStopped: Bool { didSet { store.set(isStopped, forKey: "isStopped") } }
    /// Part of the app lists could not be read, so computer use went off.
    var listsAreDamaged = false

    init(store: UserDefaults = .standard) {
        self.store = store
        if let id = store.string(forKey: "deviceID") {
            deviceID = id
        } else {
            deviceID = UUID().uuidString.lowercased()
            store.set(deviceID, forKey: "deviceID")
        }
        address = store.string(forKey: "address").flatMap(PebbleAddress.init)
        isStopped = store.bool(forKey: "isStopped")
        let allowed: Loaded<AppInfo> = Self.load(store, "allowedApps")
        let blocked: Loaded<AppInfo> = Self.load(store, "blockedApps")
        allowedApps = allowed.entries
        blockedApps = blocked.entries
        let isDamaged = allowed.isDamaged || blocked.isDamaged
        listsAreDamaged = isDamaged
        computerUse = store.bool(forKey: "computerUse") && !isDamaged
        if isDamaged { store.set(false, forKey: "computerUse") }
    }

    /// The person saw that something is missing: keep what could be read. The
    /// old data stays beside it.
    func acceptLists() {
        guard listsAreDamaged else { return }
        (allowedApps, blockedApps) = (allowedApps, blockedApps)
        listsAreDamaged = false
    }

    /// Our own window shows the approvals, so no agent may ever use it.
    nonisolated static let ownBundleID = "io.github.rinrin32.pebble"

    var controlSettings: ControlSettings {
        ControlSettings(
            enabled: computerUse && !isStopped, allowed: Set(allowedApps.map(\.bundleID)),
            blocked: Set(blockedApps.map(\.bundleID) + [Self.ownBundleID]), pebbleOrigin: address?.originText)
    }

    private struct Loaded<T> {
        var entries: [T] = []
        var isDamaged = false
    }

    private struct Entry<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: any Decoder) { value = try? T(from: decoder) }
    }

    private func save<T: Codable>(_ value: [T], _ key: String) {
        let old: Loaded<T> = Self.load(store, key)
        if old.isDamaged { store.set(store.object(forKey: key), forKey: key + ".damaged") }
        store.set(try? JSONEncoder().encode(value), forKey: key)
    }

    /// Entry by entry: one bad entry must not unblock the other apps.
    private static func load<T: Decodable>(_ store: UserDefaults, _ key: String) -> Loaded<T> {
        guard let stored = store.object(forKey: key) else { return Loaded() }
        guard let data = stored as? Data, let entries = try? JSONDecoder().decode([Entry<T>].self, from: data)
        else { return Loaded(isDamaged: true) }
        let good = entries.compactMap(\.value)
        return Loaded(entries: good, isDamaged: good.count < entries.count)
    }
}
