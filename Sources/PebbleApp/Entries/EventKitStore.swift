@preconcurrency import EventKit
import PebbleProtocol

/// `EntryStore` on top of EventKit. Finding, checking and saving an entry is
/// one step of the actor, so nothing of ours gets in between.
actor EventKitStore: EntryStore {
    private let store: EKEventStore

    init(store: EKEventStore = EKEventStore()) { self.store = store }

    func ask(_ kind: EntryKind) async {
        switch kind {
        case .event: _ = try? await store.requestFullAccessToEvents()
        case .reminder: _ = try? await store.requestFullAccessToReminders()
        }
    }

    func hasAccess(_ kind: EntryKind) -> Bool {
        EKEventStore.authorizationStatus(for: kind.type) == .fullAccess
    }

    func lists(_ kind: EntryKind) -> [EntryList] {
        store.calendars(for: kind.type)
            .map { EntryList(id: $0.calendarIdentifier, name: $0.title, writable: $0.allowsContentModifications) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: Events

    func events(from: When, to: When, calendars: Set<String>) throws -> [Event] {
        let picked = self.calendars(.event, calendars)
        // An empty or missing list would mean every calendar.
        guard !picked.isEmpty else { return [] }
        // An end that is a day includes that day.
        let end = to.isDay ? Calendar.local.date(byAdding: .day, value: 1, to: to.date())! : to.date()
        let found = store.events(
            matching: store.predicateForEvents(withStart: from.date(), end: end, calendars: picked))
        return found.sorted { $0.compareStartDate(with: $1) == .orderedAscending }.map(Event.init)
    }

    func create(_ event: Event, alertMinutes: Int?, _ check: @Sendable () throws -> Void) throws -> Event {
        guard let calendar = calendars(.event, [event.calendarID]).first else { throw DeviceError.gone }
        let new = EKEvent(eventStore: store)
        new.calendar = calendar
        new.set(event, over: nil)
        if let alertMinutes { new.set(.minutesBefore(alertMinutes)) }
        try check()
        try Task.checkCancellation()
        try orReset { try store.save(new, span: .thisEvent) }
        return Event(new)
    }

    func updateEvent(_ id: String, alert: AlertChange, _ check: @Sendable (Event) throws -> Event) throws -> Event {
        let event = try find(id)
        let old = Event(event)
        do {
            event.set(try check(old), over: old)
            event.set(alert)
            try Task.checkCancellation()
            try store.save(event, span: .thisEvent)
        } catch {
            event.rollback()
            throw Self.refusal(error)
        }
        return Event(event)
    }

    func deleteEvent(_ id: String, _ check: @Sendable (Event) throws -> Void) throws {
        let event = try find(id)
        try check(Event(event))
        try Task.checkCancellation()
        try orReset { try store.remove(event, span: .thisEvent) }
    }

    /// What could not be saved must not come along with the next change.
    private func orReset(_ change: () throws -> Void) throws {
        do { try change() } catch {
            store.reset()
            throw Self.refusal(error)
        }
    }

    /// Only for what macOS refuses before it saves anything. The rest stays
    /// as it is, and counts as "may have been saved".
    private static func refusal(_ error: any Error) -> any Error {
        let refusals: [EKError.Code] = [
            .eventNotMutable, .noCalendar, .noStartDate, .noEndDate, .datesInverted, .calendarReadOnly,
            .calendarIsImmutable, .durationGreaterThanRecurrence, .alarmGreaterThanRecurrence,
            .startDateTooFarInFuture, .startDateCollidesWithOtherOccurrence, .objectBelongsToDifferentStore,
            .invalidSpan, .calendarDoesNotAllowEvents, .calendarDoesNotAllowReminders,
            .recurringReminderRequiresDueDate, .eventStoreNotAuthorized,
        ]
        guard let code = (error as? EKError)?.code, refusals.contains(code) else { return error }
        return DeviceError(.failed, "macOS refused this, nothing was saved.")
    }

    /// Every occurrence of a repeating event has the same identifier, so ours
    /// carries the start too (see `Event.init`).
    private func find(_ id: String) throws -> EKEvent {
        store.refreshSourcesIfNecessary()
        guard let (identifier, start) = EventID.read(id) else { throw DeviceError.gone }
        let calendars = store.calendars(for: .event)
        guard !calendars.isEmpty else { throw DeviceError.gone }
        let near = store.predicateForEvents(withStart: start - 1, end: start + 86_400, calendars: calendars)
        let match = store.events(matching: near).first {
            $0.eventIdentifier == identifier && $0.startDate.timeIntervalSince(start).magnitude < 1
        }
        // Somebody may have been invited a moment ago.
        guard let match, match.refresh() else { throw DeviceError.gone }
        return match
    }

    // MARK: Reminders

    func reminders(lists: Set<String>, done: Bool) async throws -> [Reminder] {
        let picked = calendars(.reminder, lists)
        guard !picked.isEmpty else { return [] }
        let predicate =
            done
            ? store.predicateForCompletedReminders(withCompletionDateStarting: nil, ending: nil, calendars: picked)
            : store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: picked)
        return await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { found in
                // Last finished first, or first due first.
                let sorted = (found ?? []).sorted {
                    done
                        ? ($0.completionDate ?? .distantPast) > ($1.completionDate ?? .distantPast)
                        : ($0.dueDateComponents?.date ?? .distantFuture)
                            < ($1.dueDateComponents?.date ?? .distantFuture)
                }
                continuation.resume(returning: sorted.compactMap(Reminder.init))
            }
        }
    }

    func create(_ reminder: Reminder, _ check: @Sendable () throws -> Void) throws -> Reminder {
        guard let list = calendars(.reminder, [reminder.listID]).first else { throw DeviceError.gone }
        let new = EKReminder(eventStore: store)
        new.calendar = list
        new.title = reminder.title
        new.notes = reminder.notes
        switch reminder.due {
        case .day(let day): new.dueDateComponents = day.components
        case .time(let date):
            new.dueDateComponents = Calendar.local.dateComponents(
                [.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: date)
            // The due time alone does not notify anyone.
            new.addAlarm(EKAlarm(absoluteDate: date))
        case nil: break
        }
        try check()
        try Task.checkCancellation()
        try orReset { try store.save(new, commit: true) }
        return try saved(new)
    }

    func updateReminder(_ id: String, _ check: @Sendable (Reminder) throws -> Reminder) throws -> Reminder {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder, let old = Reminder(reminder) else {
            throw DeviceError.gone
        }
        do {
            reminder.isCompleted = try check(old).done
            try Task.checkCancellation()
            try store.save(reminder, commit: true)
        } catch {
            reminder.rollback()
            throw Self.refusal(error)
        }
        return try saved(reminder)
    }

    private func saved(_ reminder: EKReminder) throws -> Reminder {
        guard let saved = Reminder(reminder) else { throw DeviceError.maybeSaved }
        return saved
    }

    private func calendars(_ kind: EntryKind, _ ids: Set<String>) -> [EKCalendar] {
        store.calendars(for: kind.type).filter { ids.contains($0.calendarIdentifier) }
    }
}

/// `<start in seconds>|<EventKit identifier>`
enum EventID {
    static func make(_ identifier: String, start: Date) -> String {
        "\(Int(start.timeIntervalSince1970.rounded(.down)))|\(identifier)"
    }

    static func read(_ id: String) -> (identifier: String, start: Date)? {
        let parts = id.split(separator: "|", maxSplits: 1)
        guard parts.count == 2, let seconds = Int(parts[0]) else { return nil }
        return (String(parts[1]), Date(timeIntervalSince1970: TimeInterval(seconds)))
    }
}

extension EntryKind {
    fileprivate var type: EKEntityType { self == .event ? .event : .reminder }
}

extension Event {
    fileprivate init(_ event: EKEvent) {
        let start: Date = event.startDate
        let end: Date = event.endDate
        self.init(
            id: EventID.make(event.eventIdentifier ?? "", start: start),
            calendarID: event.calendar.calendarIdentifier,
            title: event.title ?? "",
            start: event.isAllDay ? .day(Day(start)) : .time(start.wholeSecond),
            // The last moment belongs to the last day, also when it is midnight.
            end: event.isAllDay ? .day(Day(max(start, end - 1))) : .time(end.wholeSecond),
            location: event.location.flatMap { $0.isEmpty ? nil : $0 },
            notes: event.notes.flatMap { $0.isEmpty ? nil : $0 },
            repeats: event.hasRecurrenceRules || event.isDetached,
            hasOthers: event.hasAttendees)
    }
}

extension EKEvent {
    fileprivate func set(_ alert: AlertChange) {
        switch alert {
        case .keep: break
        case .remove: alarms = nil
        case .minutesBefore(let minutes): alarms = [EKAlarm(relativeOffset: TimeInterval(-60 * minutes))]
        }
    }

    /// Sets only what differs from `old`: the rest may hold more than we read.
    fileprivate func set(_ new: Event, over old: Event?) {
        if new.title != old?.title { title = new.title }
        if new.location != old?.location { location = new.location }
        if new.notes != old?.notes { notes = new.notes }
        if new.start != old?.start || new.end != old?.end {
            isAllDay = new.start.isDay
            startDate = new.start.date()
            endDate = new.end.date()
        }
    }
}

extension Reminder {
    /// Nil without a list: it was deleted meanwhile. Reads the list only once,
    /// as it can be lost at any moment.
    fileprivate init?(_ reminder: EKReminder) {
        guard let list = reminder.calendar else { return nil }
        let due = reminder.dueDateComponents.flatMap { parts -> When? in
            guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
            guard parts.hour != nil else { return .day(Day(year: year, month: month, day: day)) }
            var calendar = Calendar.local
            if let zone = parts.timeZone { calendar.timeZone = zone }
            return calendar.date(from: parts).map { .time($0.wholeSecond) }
        }
        self.init(
            id: reminder.calendarItemIdentifier, listID: list.calendarIdentifier,
            title: reminder.title ?? "", due: due, done: reminder.isCompleted,
            notes: reminder.notes.flatMap { $0.isEmpty ? nil : $0 })
    }
}

extension Date {
    fileprivate var wholeSecond: Date { Date(timeIntervalSince1970: timeIntervalSince1970.rounded(.down)) }
}
