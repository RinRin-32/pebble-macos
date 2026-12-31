import PebbleProtocol

/// What pebble may do with the entries on this Mac, as switched on in Settings.
struct Access: Equatable, Sendable {
    var calendar = false
    var reminders = false
    /// Creating, changing and deleting. Off means pebble can only read.
    var changes = false
    var calendarIDs: Set<String> = []
    var listIDs: Set<String> = []

    func isOn(_ kind: EntryKind) -> Bool { kind == .event ? calendar : reminders }
    func picked(_ kind: EntryKind) -> Set<String> { kind == .event ? calendarIDs : listIDs }
    func isReduced(from old: Access) -> Bool {
        old.calendar && !calendar || old.reminders && !reminders || old.changes && !changes
            || !calendarIDs.isSuperset(of: old.calendarIDs) || !listIDs.isSuperset(of: old.listIDs)
    }
    var hasEntries: Bool { calendar || reminders }
}

enum EntryKind: Sendable, CaseIterable { case event, reminder }

extension DeviceStatus {
    /// `enabled` says that there is anything at all: pebble ignores the
    /// capabilities of a device that is not.
    init(
        computerIsOn: Bool, screen: Bool, accessibility: Bool, approves: Bool, entries: Access,
        granted: Set<EntryKind>
    ) {
        var capabilities: [String] = []
        if computerIsOn, screen, accessibility { capabilities.append("computer") }
        if entries.calendar, granted.contains(.event) { capabilities.append("calendar") }
        if entries.reminders, granted.contains(.reminder) { capabilities.append("reminders") }
        self.init(
            enabled: computerIsOn || !capabilities.isEmpty, capabilities: capabilities,
            permissions: [
                "screen": screen, "accessibility": accessibility, "calendar": granted.contains(.event),
                "reminders": granted.contains(.reminder), "changes": entries.changes,
            ],
            approves: approves)
    }
}

extension DeviceError {
    static func off(_ name: String) -> DeviceError {
        DeviceError(.off, "\(name) access is switched off in the pebble app.")
    }
    static func noPermission(_ name: String) -> DeviceError {
        DeviceError(.permission, "macOS does not let the pebble app use \(name).")
    }
    static let reduced = DeviceError(.off, "Stopped: access was changed in the pebble app. Look again.")
}
