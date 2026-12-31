import Foundation
import PebbleProtocol

/// The rules of docs/SAFETY.md for calendar and reminder requests, without any
/// macOS calls. `access` is read for every request, so a switch counts at once.
struct EntryService: Sendable {
    let store: any EntryStore
    var isLocked: @Sendable () -> Bool = { false }
    let access: @Sendable () async -> Access

    static let maxDays = 62
    static let maxItems = 200
    /// Long notes count too: an answer stays a reasonable size.
    static let maxCharacters = 200_000

    func handle(_ request: DeviceRequest) async -> Result<JSONValue, DeviceError> {
        do {
            return .success(try await run(request.action, Params(request.params)))
        } catch let error as DeviceError {
            return .failure(error)
        } catch {
            return .failure(DeviceError(.failed, "macOS could not do this."))
        }
    }

    private func run(_ action: Action, _ params: Params) async throws -> JSONValue {
        guard let kind = action.entryKind else {
            throw DeviceError(.unsupported, "This device cannot do that.")
        }
        if isLocked() { throw DeviceError(.locked, "The screen is locked.") }
        let access = await access()
        guard access.isOn(kind) else {
            throw DeviceError.off(kind.name)
        }
        guard await store.hasAccess(kind) else {
            throw DeviceError.noPermission(kind.name)
        }
        if action.acts, !access.changes {
            throw DeviceError(.denied, "The pebble app is set to reading only.")
        }
        // Dropping one could report a change as done that never was.
        if let extra = params.names.subtracting(action.entryParams).sorted().first {
            throw bad("\(action.rawValue) has no \(extra).")
        }
        let expect = Params(params.json["expect"] ?? [:])
        if let extra = expect.names.subtracting(action.expectParams).sorted().first {
            throw bad("\(action.rawValue) has no expect.\(extra).")
        }
        let lists = await store.lists(kind).filter { access.picked(kind).contains($0.id) }

        switch action {
        case .calendarList: return ["calendars": .array(lists.map(\.json))]
        case .reminderLists: return ["lists": .array(lists.map(\.json))]
        case .calendarEvents: return try await events(params, lists)
        case .reminderItems: return try await reminders(params, lists)

        case .calendarCreate:
            let event = try params.newEvent()
            try mustWrite(event.calendarID, lists)
            let alert = try params.alertMinutes()
            return ["event": try await store.create(event, alertMinutes: alert).json]

        case .calendarUpdate:
            let (id, expect, change) = (try params.need("id"), try params.expectedEvent(), try params.eventChange())
            let alert: AlertChange =
                params.names.contains("alert_minutes")
                ? try params.alertMinutes().map { .minutesBefore($0) } ?? .remove : .keep
            let event = try await store.updateEvent(id, alert: alert) { event in
                try mustMatch(event, expect, lists)
                return try change.applied(to: event)
            }
            return ["event": event.json]

        case .calendarDelete:
            let (id, expect) = (try params.need("id"), try params.expectedEvent())
            try await store.deleteEvent(id) { try mustMatch($0, expect, lists) }
            return [:]

        case .reminderCreate:
            let reminder = Reminder(
                listID: try params.need("list_id"), title: try params.need("title"), due: try params.when("due"),
                notes: try params.string("notes"))
            try mustWrite(reminder.listID, lists)
            return ["item": try await store.create(reminder).json]

        case .reminderComplete:
            let (id, title) = (try params.need("id"), try params.expected("title"))
            guard let done = try params.bool("done") else { throw bad("done is missing.") }
            let item = try await store.updateReminder(id) { reminder in
                guard lists.contains(where: { $0.id == reminder.listID }) else { throw DeviceError.gone }
                guard reminder.title == title else { throw DeviceError.changed }
                try mustWrite(reminder.listID, lists)
                var reminder = reminder
                reminder.done = done
                return reminder
            }
            return ["item": item.json]

        default: throw DeviceError(.unsupported, "This device cannot do that.")
        }
    }

    // MARK: Reading

    private func events(_ params: Params, _ lists: [EntryList]) async throws -> JSONValue {
        let (from, to) = (try params.needWhen("start"), try params.needWhen("end"))
        guard from.date() <= to.date() else { throw bad("end is before start.") }
        guard let limit = Calendar.local.date(byAdding: .day, value: Self.maxDays, to: from.date()),
            to.date() <= limit
        else { throw bad("At most \(Self.maxDays) days at a time.") }
        let calendars = try visible(params.string("calendar_id"), lists)
        // No calendars means "all" to EventKit: never ask it then.
        let found = calendars.isEmpty ? [] : try await store.events(from: from, to: to, calendars: calendars)
        let query = try params.string("query") ?? ""
        return limited(
            "events",
            found.filter { event in
                calendars.contains(event.calendarID)
                    && (query.isEmpty
                        || [event.title, event.location, event.notes].contains {
                            $0?.localizedStandardContains(query) == true
                        })
            }.map(\.json))
    }

    private func reminders(_ params: Params, _ lists: [EntryList]) async throws -> JSONValue {
        let picked = try visible(params.string("list_id"), lists)
        let done = try params.bool("done") ?? false
        let found = picked.isEmpty ? [] : try await store.reminders(lists: picked, done: done)
        return limited("items", found.filter { picked.contains($0.listID) }.map(\.json))
    }

    private func visible(_ id: String?, _ lists: [EntryList]) throws -> Set<String> {
        guard let id else { return Set(lists.map(\.id)) }
        guard lists.contains(where: { $0.id == id }) else { throw unknownList }
        return [id]
    }

    private func limited(_ key: String, _ items: [JSONValue]) -> JSONValue {
        var characters = 0
        let kept = items.prefix(Self.maxItems).prefix {
            characters += ($0["title"]?.string?.count ?? 0) + ($0["notes"]?.string?.count ?? 0)
            return characters <= Self.maxCharacters
        }
        return [key: .array(Array(kept)), "more": .bool(kept.count < items.count)]
    }

    // MARK: Changing

    private func mustMatch(_ event: Event, _ expect: ExpectedEvent, _ lists: [EntryList]) throws {
        guard lists.contains(where: { $0.id == event.calendarID }) else { throw DeviceError.gone }
        guard event.title == expect.title, event.start == expect.start,
            expect.notes == nil || expect.notes == event.notes ?? "",
            expect.location == nil || expect.location == event.location ?? ""
        else { throw DeviceError.changed }
        try mustWrite(event.calendarID, lists)
        if event.hasOthers {
            throw DeviceError(.denied, "Other people are in this event and would get mail. Change it in Calendar.")
        }
    }

    private func mustWrite(_ id: String, _ lists: [EntryList]) throws {
        guard let list = lists.first(where: { $0.id == id }) else { throw unknownList }
        guard list.writable else { throw DeviceError(.denied, "“\(list.name)” cannot be changed.") }
    }

    private var unknownList: DeviceError { bad("There is no such calendar or list.") }
}

/// What the person saw. Nil for notes or location: not shown, so not compared.
struct ExpectedEvent: Sendable {
    var title: String
    var start: When
    var notes: String?
    var location: String?
}

/// The fields of `calendar_update` that are to change.
struct EventChange: Sendable {
    var title: String?
    var start: When?
    var end: When?
    var location: String?
    var notes: String?

    func applied(to old: Event) throws -> Event {
        var event = old
        if let title { event.title = title }
        if let location { event.location = location.isEmpty ? nil : location }
        if let notes { event.notes = notes.isEmpty ? nil : notes }
        if let start {
            event.start = start
            event.end = try end ?? Self.moved(old, to: start)
        } else if let end {
            event.end = end
        }
        try event.checkTimes()
        return event
    }

    /// A new start without an end keeps the length.
    private static func moved(_ old: Event, to start: When) throws -> When {
        switch (old.start, old.end, start) {
        case (.time(let from), .time(let to), .time(let new)):
            return .time(new + to.timeIntervalSince(from))
        case (.day(let from), .day(let to), .day(let new)):
            let calendar = Calendar.local
            let days = calendar.dateComponents([.day], from: from.start(), to: to.start()).day ?? 0
            return .day(Day(calendar.date(byAdding: .day, value: days, to: new.start()) ?? new.start()))
        default:
            throw bad("Give start and end to change between all-day and a time.")
        }
    }
}

extension Event {
    fileprivate func checkTimes() throws {
        guard start.isDay == end.isDay else { throw bad("start and end have to be both dates or both times.") }
        guard start.date() <= end.date() else { throw bad("end is before start.") }
    }

    var json: JSONValue {
        .object(
            [
                "id": .string(id), "calendar_id": .string(calendarID), "title": .string(title),
                "start": .string(start.text()), "end": .string(end.text()), "all_day": .bool(start.isDay),
                "repeats": .bool(repeats), "others": hasOthers ? .bool(true) : nil,
                "location": location.map(JSONValue.string),
                "notes": notes.map(JSONValue.string),
            ].compactMapValues { $0 })
    }
}

extension Reminder {
    var json: JSONValue {
        .object(
            [
                "id": .string(id), "list_id": .string(listID), "title": .string(title), "done": .bool(done),
                "due": due.map { .string($0.text()) }, "notes": notes.map(JSONValue.string),
            ].compactMapValues { $0 })
    }
}

extension EntryList {
    var json: JSONValue { ["id": .string(id), "name": .string(name), "writable": .bool(writable)] }
}

extension EntryKind {
    var name: String { self == .event ? "Calendar" : "Reminders" }
}

extension Action {
    fileprivate var expectParams: Set<String> {
        self == .reminderComplete ? ["title"] : ["title", "start", "notes", "location"]
    }

    fileprivate var entryParams: Set<String> {
        switch self {
        case .calendarEvents: ["start", "end", "calendar_id", "query"]
        case .calendarCreate:
            ["calendar_id", "title", "start", "end", "all_day", "location", "notes", "alert_minutes"]
        case .calendarUpdate:
            ["id", "expect", "title", "start", "end", "all_day", "location", "notes", "alert_minutes"]
        case .calendarDelete: ["id", "expect"]
        case .reminderItems: ["list_id", "done"]
        case .reminderCreate: ["list_id", "title", "due", "notes"]
        case .reminderComplete: ["id", "expect", "done"]
        default: []
        }
    }

    var entryKind: EntryKind? {
        switch self {
        case .calendarList, .calendarEvents, .calendarCreate, .calendarUpdate, .calendarDelete: .event
        case .reminderLists, .reminderItems, .reminderCreate, .reminderComplete: .reminder
        default: nil
        }
    }
}

extension Params {
    func alertMinutes() throws -> Int? {
        let minutes = try int("alert_minutes")
        if let minutes, !(0...40_320).contains(minutes) { throw bad("alert_minutes has to be 0 to 40320.") }
        return minutes
    }

    /// The person approved something with this title, so it has to be there,
    /// also when it is empty.
    func expected(_ key: String) throws -> String {
        guard let text = json["expect"]?[key]?.string else { throw bad("expect.\(key) is missing.") }
        return text
    }

    func expectedEvent() throws -> ExpectedEvent {
        guard let start = When(try expected("start")) else { throw bad("expect.start is not valid.") }
        let expect = Params(json["expect"] ?? [:])
        return ExpectedEvent(
            title: try expected("title"), start: start,
            notes: expect.names.contains("notes") ? try expected("notes") : nil,
            location: expect.names.contains("location") ? try expected("location") : nil)
    }

    func newEvent() throws -> Event {
        let event = Event(
            calendarID: try need("calendar_id"), title: try need("title"), start: try needWhen("start"),
            end: try needWhen("end"), location: try string("location"), notes: try string("notes"))
        try event.checkTimes()
        try checkAllDay(event.start)
        return event
    }

    func eventChange() throws -> EventChange {
        let change = EventChange(
            title: try string("title"), start: try when("start"), end: try when("end"),
            location: try string("location"), notes: try string("notes"))
        if change.title?.isEmpty == true { throw bad("title is empty.") }
        if let when = change.start ?? change.end { try checkAllDay(when) }
        return change
    }

    private func checkAllDay(_ when: When) throws {
        if let allDay = try bool("all_day"), allDay != when.isDay {
            throw bad(allDay ? "All-day events use dates without a time." : "Events with a time need an offset.")
        }
    }
}
