import PebbleProtocol

/// A calendar or a reminder list.
struct EntryList: Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    var writable: Bool
}

struct Event: Equatable, Sendable {
    var id = ""
    var calendarID: String
    var title: String
    var start: When
    /// For an all-day event, its last day.
    var end: When
    var location: String?
    var notes: String?
    var repeats = false
    /// Changing it would send mail to the other people in it.
    var hasOthers = false
}

enum AlertChange: Equatable, Sendable {
    case keep, remove
    case minutesBefore(Int)
}

struct Reminder: Equatable, Sendable {
    var id = ""
    var listID: String
    var title: String
    var due: When?
    var done = false
    var notes: String?
}

/// The entries on this Mac. `EntryService` holds the rules; this only does.
/// An `update` or `delete` finds the entry again, calls `check` with what is
/// there now, and changes it only if that does not throw. A `create` calls it
/// too, right before saving: it may have waited for something else. What saving throws is
/// a `DeviceError` only when surely nothing was saved.
protocol EntryStore: Sendable {
    func hasAccess(_ kind: EntryKind) async -> Bool
    /// Shows the question of macOS the first time, later nothing.
    func ask(_ kind: EntryKind) async
    func lists(_ kind: EntryKind) async -> [EntryList]

    func events(from: When, to: When, calendars: Set<String>) async throws -> [Event]
    func create(_ event: Event, alertMinutes: Int?, _ check: @Sendable () throws -> Void) async throws -> Event
    func updateEvent(_ id: String, alert: AlertChange, _ check: @Sendable (Event) throws -> Event) async throws
        -> Event
    func deleteEvent(_ id: String, _ check: @Sendable (Event) throws -> Void) async throws

    func reminders(lists: Set<String>, done: Bool) async throws -> [Reminder]
    func create(_ reminder: Reminder, _ check: @Sendable () throws -> Void) async throws -> Reminder
    func updateReminder(_ id: String, _ check: @Sendable (Reminder) throws -> Reminder) async throws -> Reminder
}

extension DeviceError {
    static let gone = DeviceError(.stale, "This entry is no longer there. Look again.")
    /// The one code that says "maybe": pebble reads all others as "not done".
    static let maybeSaved = DeviceError(.timeout, "This may have been saved. Look before you try again.")
    /// Looking again in the same way would shorten it again.
    static let shortened = DeviceError(
        .stale,
        "The text you compared with was shortened. Look at fewer days or at one list. "
            + "If it is still shortened, this entry can only be changed on the device itself.")
    static let changed = DeviceError(.stale, "This entry changed since it was approved. Look again.")
}
