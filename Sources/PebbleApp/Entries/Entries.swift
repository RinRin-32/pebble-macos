import Foundation
import Observation

/// The switches for calendar and reminders, and what macOS allows. Independent
/// of computer use: approving is up to pebble's card.
@MainActor @Observable
final class Entries {
    var access: Access {
        didSet {
            guard access != oldValue else { return }
            save()
            if access.isReduced(from: oldValue) { accessReduced() }
        }
    }
    /// What macOS allows. Only the person can change it.
    private(set) var granted: Set<EntryKind> = []
    /// All calendars and lists, to pick from. Empty without the permission.
    private(set) var lists: [EntryKind: [EntryList]] = [:]

    @ObservationIgnored var accessReduced: () -> Void = {}
    @ObservationIgnored let store: any EntryStore
    @ObservationIgnored private let defaults: UserDefaults

    init(store: any EntryStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        func ids(_ key: String) -> Set<String> { Set(defaults.object(forKey: key) as? [String] ?? []) }
        access = Access(
            calendar: defaults.bool(forKey: "calendar"), reminders: defaults.bool(forKey: "reminders"),
            changes: defaults.bool(forKey: "entryChanges"), calendarIDs: ids("calendarIDs"), listIDs: ids("listIDs"))
    }

    /// Lets `computer` pass its calendar and reminder requests on to the rules.
    func connect(to computer: ComputerUse, isLocked: @escaping @Sendable () -> Bool) {
        let service = EntryService(store: store, isLocked: isLocked, access: { @MainActor [self] in access })
        computer.handleEntry = { await service.handle($0) }
        accessReduced = { [weak computer] in computer?.endEntry(.reduced) }
    }

    /// macOS asks the first time one is switched on, and never at another time.
    func setOn(_ on: Bool, _ kind: EntryKind) async {
        if kind == .event { access.calendar = on } else { access.reminders = on }
        if on { await store.ask(kind) }
        await refresh()
    }

    func setPicked(_ on: Bool, _ kind: EntryKind, _ id: String) {
        let key = kind == .event ? \Access.calendarIDs : \Access.listIDs
        if on { access[keyPath: key].insert(id) } else { access[keyPath: key].remove(id) }
    }

    /// macOS sends no notice when the person changes a permission. The lists are
    /// only needed in Settings.
    func refresh(lists withLists: Bool = true) async {
        for kind in EntryKind.allCases {
            let isGranted = await store.hasAccess(kind)
            let isNew = isGranted != granted.contains(kind)
            if isNew {
                if isGranted { granted.insert(kind) } else { granted.remove(kind) }
            }
            guard withLists || isNew else { continue }
            let found = isGranted && access.isOn(kind) ? await store.lists(kind) : []
            if found != lists[kind] ?? [] { lists[kind] = found }
        }
    }

    /// The switches were set for one pebble, so another one starts with all off.
    func forget() { access = Access() }

    private func save() {
        defaults.set(access.calendar, forKey: "calendar")
        defaults.set(access.reminders, forKey: "reminders")
        defaults.set(access.changes, forKey: "entryChanges")
        defaults.set(access.calendarIDs.sorted(), forKey: "calendarIDs")
        defaults.set(access.listIDs.sorted(), forKey: "listIDs")
    }
}
