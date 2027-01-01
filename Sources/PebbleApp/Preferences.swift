import Foundation
import Observation
import PebbleKit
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
    /// Stop was pressed. Holds for every chat, also over a restart, until the
    /// person switches computer use on again.
    var isStopped: Bool { didSet { store.set(isStopped, forKey: "isStopped") } }
    /// The small panel with what the agent sees.
    var showsLive: Bool { didSet { store.set(!showsLive, forKey: "hidesLive") } }
    /// Chats in the system's own elements instead of pebble's page. Off at first.
    var nativeChats: Bool { didSet { store.set(nativeChats, forKey: "nativeChats") } }
    /// Part of the app list could not be read, so computer use went off.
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
        showsLive = !store.bool(forKey: "hidesLive")
        nativeChats = store.bool(forKey: "nativeChats")
        let loaded = Self.loadApps(store)
        apps = Self.onePerApp(loaded.entries)
        listsAreDamaged = loaded.isDamaged
        computerUse = store.bool(forKey: "computerUse") && !loaded.isDamaged
        if loaded.isDamaged { store.set(false, forKey: "computerUse") }
    }

    /// The person saw that something is missing: keep what could be read. The
    /// old data stays beside it.
    func acceptLists() {
        guard listsAreDamaged else { return }
        let good = apps
        apps = good
        listsAreDamaged = false
    }

    /// Our own window shows the approvals, so no agent may ever use it.
    nonisolated static let ownBundleID = "io.github.rinrin32.pebble"

    func access(_ bundleID: String) -> AppAccess? {
        apps.first { $0.id.lowercased() == bundleID.lowercased() }?.access
    }

    /// We never write two entries for one app. Of two in the file the stricter
    /// one counts, and no signer when they name different ones.
    private static func onePerApp(_ entries: [AppEntry]) -> [AppEntry] {
        entries.reduce(into: []) { kept, entry in
            guard let i = kept.firstIndex(where: { $0.app.isSame(as: entry.app) }) else { return kept.append(entry) }
            let signer = kept[i].signer == entry.signer ? entry.signer : nil
            if entry.access < kept[i].access { kept[i] = entry }
            kept[i].signer = signer
        }
    }

    /// Apps with access count as far as `confirmed` goes, blocked ones always.
    func controlSettings(confirmed: [String: ConfirmedAccess] = [:]) -> ControlSettings {
        let allowed = apps.filter {
            $0.access != .never && $0.signer != nil && confirmed[$0.id.lowercased()]?.signer == $0.signer
        }
        let own = allowed.filter { $0.access == .onItsOwn && confirmed[$0.id.lowercased()]?.access == .onItsOwn }
        return ControlSettings(
            enabled: computerUse && !isStopped, allowed: Set(allowed.map(\.id)),
            blocked: Set(apps.filter { $0.access == .never }.map(\.id) + [Self.ownBundleID]),
            pebbleOrigin: address?.originText, onItsOwnApps: Set(own.map(\.id)),
            signers: Dictionary(allowed.compactMap { e in e.signer.map { (e.id, $0) } }) { a, _ in a })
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

    /// Before there was one list, blocked apps had their own. They stay blocked;
    /// allowed ones had no signer, so the Mac asks about them again.
    private static func loadApps(_ store: UserDefaults) -> Loaded<AppEntry> {
        if store.object(forKey: "apps") != nil { return load(store, "apps") }
        let blocked: Loaded<AppInfo> = load(store, "blockedApps")
        return Loaded(entries: blocked.entries.map { AppEntry(app: $0, access: .never) }, isDamaged: blocked.isDamaged)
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
