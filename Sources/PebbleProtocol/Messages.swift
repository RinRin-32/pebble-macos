import Foundation

/// The wire format between this app and pebble. See docs/PROTOCOL.md; the two
/// must change together, and pebble's side with them.
public let protocolVersion = 1

public enum Action: String, Codable, Sendable, CaseIterable {
    case listApps = "list_apps"
    case check, open, observe, click, type, key, scroll, end
    case calendarList = "calendar_list"
    case calendarEvents = "calendar_events"
    case calendarCreate = "calendar_create"
    case calendarUpdate = "calendar_update"
    case calendarDelete = "calendar_delete"
    case reminderLists = "reminder_lists"
    case reminderItems = "reminder_items"
    case reminderCreate = "reminder_create"
    case reminderComplete = "reminder_complete"

    /// Whether the action changes something on the device.
    public var acts: Bool {
        switch self {
        case .open, .click, .type, .key, .scroll, .calendarCreate, .calendarUpdate, .calendarDelete,
            .reminderCreate, .reminderComplete: true
        case .listApps, .check, .observe, .end, .calendarList, .calendarEvents, .reminderLists,
            .reminderItems: false
        }
    }
}

public enum ErrorCode: String, Codable, Sendable {
    case off, stopped, locked, permission, blocked, denied, stale, timeout, unsupported, failed
}
