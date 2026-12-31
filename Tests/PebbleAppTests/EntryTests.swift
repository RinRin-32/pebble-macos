@preconcurrency import EventKit
import Foundation
import PebbleProtocol
import Testing

@testable import PebbleApp

final class Lock: @unchecked Sendable { var isLocked = false }

actor FakeStore: EntryStore {
    /// Locked while a change waits for the store.
    var locksBeforeAChange: Lock?
    func lockBeforeAChange(_ lock: Lock) { locksBeforeAChange = lock }
    var hasAccess = true
    /// What the person answers when macOS asks.
    var answer = false
    var asked: [EntryKind] = []
    var events: [Event]
    var items: [Reminder]
    var writes = 0
    var looks = 0
    /// Thrown by every change after its checks.
    var problem: (any Error)?
    var alert: AlertChange?

    init(events: [Event] = [], items: [Reminder] = []) { (self.events, self.items) = (events, items) }

    func set(hasAccess: Bool, answer: Bool = false) { (self.hasAccess, self.answer) = (hasAccess, answer) }
    func hasAccess(_ kind: EntryKind) -> Bool { hasAccess }
    func ask(_ kind: EntryKind) {
        asked.append(kind)
        hasAccess = hasAccess || answer
    }
    func lists(_ kind: EntryKind) -> [EntryList] {
        [
            EntryList(id: "home", name: "Home", writable: true),
            EntryList(id: "holidays", name: "Holidays", writable: false),
            EntryList(id: "secret", name: "Secret", writable: true),
        ]
    }

    // Returns everything on purpose: the service has to filter again.
    func events(from: When, to: When, calendars: Set<String>) -> [Event] {
        looks += 1
        return events
    }
    func fail(with problem: any Error) { self.problem = problem }
    private func write() throws {
        if let problem { throw problem }
        writes += 1
    }
    func create(_ event: Event, alertMinutes: Int?, _ check: @Sendable () throws -> Void) throws -> Event {
        locksBeforeAChange?.isLocked = true
        try check()
        try write()
        return event
    }
    func updateEvent(_ id: String, alert: AlertChange, _ check: @Sendable (Event) throws -> Event) throws -> Event {
        guard let event = events.first(where: { $0.id == id }) else { throw DeviceError.gone }
        locksBeforeAChange?.isLocked = true
        let new = try check(event)
        try write()
        self.alert = alert
        return new
    }
    func deleteEvent(_ id: String, _ check: @Sendable (Event) throws -> Void) throws {
        guard let event = events.first(where: { $0.id == id }) else { throw DeviceError.gone }
        locksBeforeAChange?.isLocked = true
        try check(event)
        try write()
    }
    func reminders(lists: Set<String>, done: Bool) -> [Reminder] {
        looks += 1
        return items.filter { $0.done == done }
    }
    func create(_ reminder: Reminder, _ check: @Sendable () throws -> Void) throws -> Reminder {
        locksBeforeAChange?.isLocked = true
        try check()
        try write()
        return reminder
    }
    func updateReminder(_ id: String, _ check: @Sendable (Reminder) throws -> Reminder) throws -> Reminder {
        guard let item = items.first(where: { $0.id == id }) else { throw DeviceError.gone }
        locksBeforeAChange?.isLocked = true
        let new = try check(item)
        try write()
        return new
    }
}

@Suite struct EntryServiceTests {
    static let all = Access(
        calendar: true, reminders: true, changes: true, calendarIDs: ["home", "holidays"], listIDs: ["home"])
    static let start = "2027-03-01T10:00:00Z"

    private func event(_ id: String = "e", _ calendar: String = "home", title: String = "Dentist") -> Event {
        Event(
            id: id, calendarID: calendar, title: title, start: When(Self.start)!, end: When("2027-03-01T11:00:00Z")!)
    }

    @Test func alertsOnUpdate() async throws {
        let store = FakeStore(events: [event()])
        let expect: JSONValue = ["title": "Dentist", "start": .string(Self.start)]
        let cases: [(JSONValue, AlertChange?)] = [
            (["id": "e", "expect": expect, "title": "Doctor"], .keep),
            (["id": "e", "expect": expect, "alert_minutes": .int(15)], .minutesBefore(15)),
            (["id": "e", "expect": expect, "alert_minutes": .int(0)], .minutesBefore(0)),
            (["id": "e", "expect": expect, "alert_minutes": .null], .remove),
        ]
        for (params, alert) in cases {
            _ = try await run(.calendarUpdate, params, store: store).get()
            #expect(await store.alert == alert)
        }
        for wrong in [JSONValue.int(-1), .int(40_321), "15"] {
            let result = await run(
                .calendarUpdate, ["id": "e", "expect": expect, "alert_minutes": wrong], store: store)
            guard case .failure(let error) = result else { throw DeviceError.gone }
            #expect(error.code == .failed)
        }
        #expect(await store.writes == cases.count)
    }

    @Test func notesAndLocationAreCompared() async {
        var full = event()
        (full.notes, full.location) = ("Bring\nthe card", "Main street")
        let store = FakeStore(events: [full, event("empty")])
        func change(_ id: String, _ seen: [String: JSONValue]) async -> [ErrorCode?] {
            let expect = seen.merging(["title": "Dentist", "start": .string(Self.start)]) { $1 }
            let params: [String: JSONValue] = ["id": .string(id), "expect": .object(expect)]
            return [
                code(await run(.calendarDelete, .object(params), store: store)),
                code(await run(.calendarUpdate, .object(params.merging(["notes": "x"]) { $1 }), store: store)),
            ]
        }
        #expect(await change("e", [:]) == [nil, nil])
        #expect(await change("e", ["notes": "Bring\nthe card", "location": "Main street"]) == [nil, nil])
        #expect(await change("empty", ["notes": "", "location": ""]) == [nil, nil])
        #expect(await store.writes == 6)
        let old: [(String, [String: JSONValue])] = [
            ("e", ["notes": "Bring"]), ("e", ["notes": ""]), ("e", ["location": "Side street"]),
            ("empty", ["notes": "Bring"]), ("empty", ["location": "Main street"]),
        ]
        for (id, seen) in old { #expect(await change(id, seen) == [.stale, .stale], "\(seen)") }
        for wrong in [["notes": .null], ["location": .int(1)], ["end": "2027-03-01"]] as [[String: JSONValue]] {
            #expect(await change("e", wrong) == [.failed, .failed], "\(wrong)")
        }
        #expect(await store.writes == 6)
    }

    /// Dropping it would report something as done that was not.
    @Test(arguments: Action.allCases.filter { $0.entryKind != nil }) func unknownParamsAreRefused(action: Action) async
    {
        let store = FakeStore(events: [event()], items: [Reminder(id: "r", listID: "home", title: "Milk")])
        let params: JSONValue = [
            "id": action == .reminderComplete ? "r" : "e", "alarm": .int(5),
            "expect": ["title": action == .reminderComplete ? "Milk" : "Dentist", "start": .string(Self.start)],
        ]
        guard case .failure(let error) = await run(action, params, store: store) else {
            Issue.record("not refused")
            return
        }
        #expect(error.code == .failed && error.message.contains(" has no "))
        #expect(await store.writes == 0)
    }

    @Test func eventsWithOthersSaySo() async throws {
        var meeting = event("m")
        meeting.hasOthers = true
        let found = try await run(
            .calendarEvents, ["start": "2027-03-01", "end": "2027-03-01"], store: FakeStore(events: [event(), meeting])
        ).get()
        guard case .array(let events)? = found["events"] else { throw DeviceError.gone }
        #expect(events.map { $0["others"] } == [nil, .bool(true)])
    }

    private func run(
        _ action: Action, _ params: JSONValue = [:], store: FakeStore, access: Access = all
    ) async -> Result<JSONValue, DeviceError> {
        let service = EntryService(store: store, isLocked: { false }, access: { access })
        return await service.handle(
            DeviceRequest(
                id: "1", session: ChatSession(id: "c", title: ""), action: action, params: params,
                deadline: .now + .seconds(5)))
    }

    private func code(_ result: Result<JSONValue, DeviceError>) -> ErrorCode? {
        if case .failure(let error) = result { error.code } else { nil }
    }

    private func change(_ id: String = "e", title: String = "Dentist", start: String = start) -> JSONValue {
        ["id": .string(id), "expect": ["title": .string(title), "start": .string(start)], "title": "Doctor"]
    }
    private func delete(_ id: String = "e", title: String = "Dentist") -> JSONValue {
        ["id": .string(id), "expect": ["title": .string(title), "start": .string(Self.start)]]
    }

    @Test func everythingIsOffAtFirst() async {
        let store = FakeStore(events: [event()])
        for action in Action.allCases where action.entryKind != nil {
            #expect(code(await run(action, store: store, access: Access())) == .off, "\(action)")
        }
        #expect(await store.writes == 0)
    }

    @Test func oneSwitchDoesNotOpenTheOther() async {
        let store = FakeStore()
        #expect(code(await run(.reminderLists, store: store, access: Access(calendar: true))) == .off)
        #expect(code(await run(.calendarList, store: store, access: Access(reminders: true))) == .off)
    }

    @Test func macOSHasTheLastWord() async {
        let store = FakeStore()
        await store.set(hasAccess: false)
        #expect(code(await run(.calendarList, store: store)) == .permission)
    }

    @Test func nothingWhileTheScreenIsLocked() async {
        let store = FakeStore(events: [event()])
        let service = EntryService(store: store, isLocked: { true }, access: { Self.all })
        for action in Action.allCases where action.entryKind != nil {
            let request = DeviceRequest(
                id: "1", session: ChatSession(id: "c", title: ""), action: action, params: change(),
                deadline: .now + .seconds(5))
            #expect(code(await service.handle(request)) == .locked, "\(action)")
        }
        #expect(await store.writes == 0)
    }

    @Test func otherActionsAreNotForTheCalendar() async {
        #expect(code(await run(.click, store: FakeStore())) == .unsupported)
    }

    @Test func readingOnlyRefusesEveryChange() async {
        let store = FakeStore(events: [event()], items: [Reminder(id: "r", listID: "home", title: "Milk")])
        var access = Self.all
        access.changes = false
        for action in Action.allCases where action.entryKind != nil && action.acts {
            #expect(code(await run(action, change(), store: store, access: access)) == .denied, "\(action)")
        }
        #expect(await store.writes == 0)
        #expect(code(await run(.calendarList, store: store, access: access)) == nil)
    }

    @Test func onlyPickedCalendarsAreVisible() async throws {
        let store = FakeStore(events: [event("a"), event("b", "secret")])
        let lists = try await run(.calendarList, store: store).get()
        #expect(
            lists == [
                "calendars": .array([
                    ["id": "home", "name": "Home", "writable": .bool(true)],
                    ["id": "holidays", "name": "Holidays", "writable": .bool(false)],
                ])
            ])
        let range: [String: JSONValue] = ["start": "2027-03-01", "end": "2027-03-02"]
        let found = try await run(.calendarEvents, .object(range), store: store).get()
        #expect(found["events"] == .array([event("a").json]))
        #expect(found["more"] == .bool(false))
        let asked = range.merging(["calendar_id": "secret"]) { $1 }
        #expect(code(await run(.calendarEvents, .object(asked), store: store)) == .failed)

        var none = Self.all
        none.calendarIDs = []
        #expect(
            try await run(.calendarEvents, .object(range), store: store, access: none).get()["events"] == .array([]))
        // A hidden event answers like one that does not exist.
        #expect(await run(.calendarDelete, delete("b"), store: store) == .failure(.gone))
        #expect(await run(.calendarDelete, delete("nope"), store: store) == .failure(.gone))
        #expect(await store.writes == 0)
    }

    @Test func rangeAndQuery() async throws {
        let store = FakeStore(events: [event("a"), event("b", title: "Café with Zoë")])
        func search(_ start: String, _ end: String, _ query: String = "") async -> Result<JSONValue, DeviceError> {
            await run(
                .calendarEvents, ["start": .string(start), "end": .string(end), "query": .string(query)], store: store)
        }
        #expect(code(await search("2027-03-01", "2027-05-02")) == nil)
        #expect(code(await search("2027-03-01", "2027-05-03")) == .failed)
        #expect(code(await search("2027-03-02", "2027-03-01")) == .failed)
        #expect(code(await search("2027-02-30", "2027-03-01")) == .failed)
        #expect(code(await search("2027-03-01T10:00:00", "2027-03-02T10:00:00")) == .failed)  // no offset
        let found = try await search("2027-03-01", "2027-03-02", "cafe").get()
        #expect(found["events"] == .array([event("b", title: "Café with Zoë").json]))
    }

    @Test func longAnswersAreCut() async throws {
        let store = FakeStore(events: (0..<250).map { event("\($0)") })
        let found = try await run(.calendarEvents, ["start": "2027-03-01", "end": "2027-03-02"], store: store).get()
        guard case .array(let events) = found["events"] else { throw DeviceError.gone }
        #expect(events.count == EntryService.maxItems)
        #expect(found["more"] == .bool(true))
    }

    /// Anyone can send an invitation with a long text.
    @Test func aLongTextHidesNothing() async throws {
        let long = String(repeating: "ก", count: 3_000_000)
        func found(_ events: [Event]) async throws -> [JSONValue] {
            let params: JSONValue = ["start": "2027-03-01", "end": "2027-03-02"]
            let data = try await run(.calendarEvents, params, store: FakeStore(events: events)).get()
            guard case .array(let found)? = data["events"] else { throw DeviceError.gone }
            #expect(data["more"] == .bool(false))
            #expect(try AppFrame.result(id: "1", .success(data)).encoded().utf8.count < 1_000_000)
            return found
        }
        var invitation = event("long", title: long)
        (invitation.location, invitation.notes) = (long, long)
        let one = try await found([event("a"), invitation, event("b")])
        #expect(one.map { $0["id"] } == ["a", "long", "b"] && one[2] == event("b").json)
        let notes = try #require(one[1]["notes"]?.string)
        #expect(notes.hasSuffix("ก… (shortened)") && (9_990...10_030).contains(notes.utf8.count))
        // One character can have any number of accents.
        invitation.title = "e" + String(repeating: "\u{301}", count: 1_000_000)
        #expect(try await found([invitation])[0]["title"]?.string?.utf8.count ?? 0 > 9_000)

        let many = try await found(
            (0..<200).map { i in
                var event = invitation
                event.id = "\(i)"
                return event
            })
        #expect(many.count == 200)
    }

    /// Too large an answer would be reported as "not done".
    @Test func aSavedChangeIsAnsweredHoweverLong() async throws {
        var full = event()
        full.notes = String(repeating: "x", count: maxFrameBytes)
        let data = try await run(.calendarUpdate, change(), store: FakeStore(events: [full])).get()
        #expect(data["event"]?["title"] == "Doctor")
        #expect(try AppFrame.result(id: "1", .success(data)).encoded().utf8.count < 100_000)
    }

    private var changes: [(Action, JSONValue)] {
        [
            (
                .calendarCreate,
                ["calendar_id": "home", "title": "x", "start": "2027-03-01", "end": "2027-03-01"]
            ),
            (.calendarUpdate, change()), (.calendarDelete, delete()),
            (.reminderCreate, ["list_id": "home", "title": "x"]),
            (.reminderComplete, ["id": "r", "expect": ["title": "Milk"], "done": .bool(true)]),
        ]
    }

    /// A change may wait behind a look that takes long.
    @Test func theLockIsCheckedAgainBeforeEveryChange() async {
        for (action, params) in changes {
            let (store, lock) = (
                FakeStore(events: [event()], items: [Reminder(id: "r", listID: "home", title: "Milk")]), Lock()
            )
            let service = EntryService(store: store, isLocked: { lock.isLocked }, access: { Self.all })
            func ask() async -> ErrorCode? {
                code(
                    await service.handle(
                        DeviceRequest(
                            id: "1", session: ChatSession(id: "c", title: ""), action: action, params: params,
                            deadline: .now + .seconds(5))))
            }
            #expect(await ask() == nil, "\(action)")
            await store.lockBeforeAChange(lock)
            #expect(await ask() == .locked, "\(action)")
            #expect(await store.writes == 1, "\(action)")
        }
    }

    /// "Look again" alone would lead to the same shortened text for ever.
    @Test func aShortenedTextSaysSo() async throws {
        var full = event()
        full.notes = String(repeating: "x", count: 20_000)
        let title = String(repeating: "y", count: 20_000)
        let store = FakeStore(events: [full], items: [Reminder(id: "r", listID: "home", title: title)])
        let range: JSONValue = ["start": "2027-03-01", "end": "2027-03-01"]
        guard case .array(let events)? = try await run(.calendarEvents, range, store: store).get()["events"],
            case .array(let items)? = try await run(.reminderItems, store: store).get()["items"]
        else { throw DeviceError.gone }
        let seen: JSONValue = [
            "title": "Dentist", "start": .string(Self.start), "notes": try #require(events[0]["notes"]),
        ]
        #expect(
            await run(.calendarUpdate, ["id": "e", "expect": seen, "notes": "x"], store: store) == .failure(.shortened))
        #expect(await run(.calendarDelete, ["id": "e", "expect": seen], store: store) == .failure(.shortened))
        let done: JSONValue = [
            "id": "r", "expect": ["title": try #require(items[0]["title"])], "done": .bool(true),
        ]
        #expect(await run(.reminderComplete, done, store: store) == .failure(.shortened))
        #expect(await store.writes == 0)
        #expect(await run(.calendarDelete, delete(title: "Other"), store: store) == .failure(.changed))
    }

    @Test func whatMayBeSavedIsNeverNotDone() async {
        let store = FakeStore(events: [event()], items: [Reminder(id: "r", listID: "home", title: "Milk")])
        #expect(Set(changes.map(\.0)) == Set(Action.allCases.filter { $0.entryKind != nil && $0.acts }))
        let problems: [(any Error, ErrorCode)] = [
            (CocoaError(.fileWriteUnknown), .timeout), (CancellationError(), .failed),
            (DeviceError(.failed, "Refused"), .failed),
        ]
        for (problem, expected) in problems {
            await store.fail(with: problem)
            for (action, params) in changes {
                #expect(code(await run(action, params, store: store)) == expected, "\(action) \(problem)")
            }
        }
    }

    /// Without calendars EventKit would look in all of them.
    @Test func nothingPickedIsNotAll() async throws {
        let store = FakeStore(events: [event()], items: [Reminder(listID: "home", title: "Milk")])
        var none = Self.all
        (none.calendarIDs, none.listIDs) = ([], [])
        let range: JSONValue = ["start": "2027-03-01", "end": "2027-03-02"]
        #expect(code(await run(.calendarEvents, range, store: store, access: none)) == nil)
        #expect(code(await run(.reminderItems, store: store, access: none)) == nil)
        #expect(await store.looks == 0)
    }

    @Test func allDayAloneIsNotIgnored() async throws {
        let store = FakeStore(events: [event()])
        func update(_ fields: [String: JSONValue]) async -> ErrorCode? {
            let expect: JSONValue = ["title": "Dentist", "start": .string(Self.start)]
            return code(
                await run(.calendarUpdate, .object(fields.merging(["id": "e", "expect": expect]) { $1 }), store: store))
        }
        #expect(await update(["all_day": .bool(true)]) == .failed)
        #expect(await update(["all_day": .bool(true), "title": "x"]) == .failed)
        #expect(await update(["all_day": .bool(false), "start": "2027-03-01", "end": "2027-03-01"]) == .failed)
        #expect(await store.writes == 0)
        #expect(await update(["all_day": .bool(false), "title": "x"]) == nil)
        #expect(await update(["all_day": .bool(true), "start": "2027-03-01", "end": "2027-03-01"]) == nil)
    }

    @Test func changesOnlyWhatWasApproved() async throws {
        let store = FakeStore(events: [event()])
        #expect(code(await run(.calendarUpdate, change(title: "Dentist "), store: store)) == .stale)
        #expect(code(await run(.calendarUpdate, change(start: "2027-03-01T10:00:01Z"), store: store)) == .stale)
        #expect(code(await run(.calendarDelete, delete(title: "Other"), store: store)) == .stale)
        #expect(code(await run(.calendarDelete, ["id": "e"], store: store)) == .failed)  // no expect
        #expect(await store.writes == 0)
        // The same moment in another zone is the same start.
        let changed = try await run(.calendarUpdate, change(start: "2027-03-01T11:00:00+01:00"), store: store).get()
        #expect(changed["event"]?["title"] == "Doctor")
        #expect(await store.writes == 1)
    }

    @Test func refusesWhatIsNotOurs() async {
        var meeting = event("m")
        meeting.hasOthers = true
        let store = FakeStore(events: [meeting, event("h", "holidays")])
        #expect(code(await run(.calendarDelete, delete("m"), store: store)) == .denied)
        #expect(code(await run(.calendarUpdate, change("m"), store: store)) == .denied)
        #expect(code(await run(.calendarUpdate, change("h"), store: store)) == .denied)
        let new: [String: JSONValue] = ["title": "x", "start": "2027-03-01", "end": "2027-03-01"]
        func create(_ calendar: JSONValue) async -> ErrorCode? {
            code(await run(.calendarCreate, .object(new.merging(["calendar_id": calendar]) { $1 }), store: store))
        }
        #expect(await create("holidays") == .denied)
        #expect(await create("secret") == .failed)
        #expect(await store.writes == 0)
        #expect(await create("home") == nil)
    }

    @Test func reminders() async throws {
        let store = FakeStore(items: [
            Reminder(id: "a", listID: "home", title: "Milk", due: When("2027-03-01")),
            Reminder(id: "b", listID: "secret", title: "Gift"),
            Reminder(id: "c", listID: "home", title: "Old", done: true),
        ])
        let open = try await run(.reminderItems, ["done": .bool(false)], store: store).get()
        #expect(
            open["items"]
                == .array([["id": "a", "list_id": "home", "title": "Milk", "done": .bool(false), "due": "2027-03-01"]]))

        func complete(_ id: JSONValue, _ title: JSONValue) async -> Result<JSONValue, DeviceError> {
            await run(.reminderComplete, ["id": id, "expect": ["title": title], "done": .bool(true)], store: store)
        }
        #expect(code(await complete("a", "Bread")) == .stale)
        #expect(code(await complete("b", "Gift")) == .stale)
        #expect(await store.writes == 0)
        #expect(try await complete("a", "Milk").get()["item"]?["done"] == .bool(true))
    }

    /// A repeating reminder keeps its title and its id from day to day.
    @Test func theDayOfAReminderIsCompared() async {
        let store = FakeStore(items: [
            Reminder(id: "day", listID: "home", title: "Pills", due: When("2027-03-02")),
            Reminder(id: "time", listID: "home", title: "Pills", due: When("2027-03-02T10:00:00Z")),
            Reminder(id: "none", listID: "home", title: "Pills"),
        ])
        func complete(_ id: String, _ due: JSONValue) async -> ErrorCode? {
            code(
                await run(
                    .reminderComplete,
                    ["id": .string(id), "expect": ["title": "Pills", "due": due], "done": .bool(true)], store: store))
        }
        for (id, due) in [("day", "2027-03-01"), ("day", ""), ("time", "2027-03-02"), ("none", "2027-03-02")] {
            #expect(await complete(id, .string(due)) == .stale, "\(id) \(due)")
        }
        for wrong in [JSONValue.null, .int(1), "soon"] { #expect(await complete("day", wrong) == .failed) }
        #expect(await store.writes == 0)
        for (id, due) in [("day", "2027-03-02"), ("time", "2027-03-02T11:00:00+01:00"), ("none", "")] {
            #expect(await complete(id, .string(due)) == nil, "\(id) \(due)")
        }
    }

    @Test func wrongTypesAreErrors() async {
        let store = FakeStore()
        #expect(code(await run(.reminderItems, ["done": "yes"], store: store)) == .failed)
        #expect(
            code(await run(.reminderCreate, ["list_id": "home", "title": "x", "due": "soon"], store: store)) == .failed)
        #expect(await store.writes == 0)
    }
}

@Suite struct EventChangeTests {
    private let timed = Event(
        calendarID: "c", title: "t", start: When("2027-03-01T10:00:00Z")!, end: When("2027-03-01T11:30:00Z")!,
        location: "Here", notes: "n")
    private let trip = Event(
        calendarID: "c", title: "t", start: When("2027-03-27")!, end: When("2027-03-29")!)

    @Test func aNewStartKeepsTheLength() throws {
        let moved = try EventChange(start: When("2027-03-02T09:00:00Z")).applied(to: timed)
        #expect(moved.end == When("2027-03-02T10:30:00Z"))
        // Across a change of the clocks, days stay days.
        #expect(try EventChange(start: When("2027-10-30")).applied(to: trip).end == When("2027-11-01"))
    }

    @Test func absentStaysAndEmptyClears() throws {
        let event = try EventChange(notes: "").applied(to: timed)
        #expect(event.notes == nil && event.location == "Here" && event.title == "t")
    }

    @Test func refusesImpossibleTimes() {
        #expect(throws: DeviceError.self) { try EventChange(end: When("2027-03-01T09:00:00Z")).applied(to: timed) }
        #expect(throws: DeviceError.self) { try EventChange(start: When("2027-03-01")).applied(to: timed) }
        #expect(throws: DeviceError.self) { try EventChange(end: When("2027-03-29T10:00:00Z")).applied(to: trip) }
    }
}

@Suite struct WhenTests {
    @Test func writesWithOffset() {
        let zone = TimeZone(identifier: "Asia/Bangkok")!
        #expect(When("2027-03-01T10:00:00Z")?.text(in: zone) == "2027-03-01T17:00:00+07:00")
        #expect(When("2027-03-01")?.text(in: zone) == "2027-03-01")
    }

    @Test func readsStrictly() {
        #expect(When("2027-03-01T10:00:00.250+07:00") == When("2027-03-01T03:00:00Z"))
        for bad in ["", "tomorrow", "2027-3-1", "2027-02-29", "2027-03-01T10:00", "2027-03-01 "] {
            #expect(When(bad) == nil, "\(bad)")
        }
    }

    @Test func eventIDs() throws {
        let id = EventID.make("AB|CD:1", start: Date(timeIntervalSince1970: 1_800_000_000))
        let read = try #require(EventID.read(id))
        #expect(read.identifier == "AB|CD:1" && read.start.timeIntervalSince1970 == 1_800_000_000)
        #expect(EventID.read("AB") == nil)
    }
}

@Test func onlyPlainDigitsAreADate() {
    #expect(When("2027-03-01") != nil)
    for text in ["２０２７-０３-０１", "٢٠٢٧-٠٣-٠١", "2027-03-0１", "2027--03-01"] { #expect(When(text) == nil, "\(text)") }
}

/// EventKit without a calendar behind it: one event, and what was saved.
private final class FakeEventKit: EKEventStore {
    // EventKit sets both itself, so the test event becomes one of these.
    class Saved: EKEvent {
        override var eventIdentifier: String! { "e" }
        override var calendar: EKCalendar! {
            get { EKCalendar(for: .event, eventStore: EKEventStore()) }
            set {}
        }
        /// False once it is deleted, which it is here for lack of a calendar.
        override func refresh() -> Bool {
            if kit.invitesOnRefresh { object_setClass(self, Meeting.self) }
            return true
        }
        override func rollback() { kit.rollbacks += 1 }
        private var kit: FakeEventKit { FakeEventKit.of(self) }
    }
    /// The same for a reminder.
    class SavedReminder: EKReminder {
        override var calendar: EKCalendar! {
            get { EKCalendar(for: .reminder, eventStore: EKEventStore()) }
            set {}
        }
        override func rollback() { FakeEventKit.of(self).rollbacks += 1 }
    }
    final class Orphan: SavedReminder {
        override var calendar: EKCalendar! {
            get { nil }
            set {}
        }
    }
    private static nonisolated(unsafe) var key = 0
    private static func of(_ object: EKObject) -> FakeEventKit {
        objc_getAssociatedObject(object, &key) as! FakeEventKit
    }
    private func own(_ object: EKObject) { objc_setAssociatedObject(object, &Self.key, self, .OBJC_ASSOCIATION_ASSIGN) }

    final class Meeting: Saved { override var hasAttendees: Bool { true } }
    lazy var home: EKCalendar = {
        let calendar = EKCalendar(for: .event, eventStore: self)
        calendar.title = "Home"
        return calendar
    }()
    lazy var event: EKEvent = {
        let event = EKEvent(eventStore: self)
        object_setClass(event, Saved.self)
        event.title = "Dentist"
        event.startDate = When(EntryServiceTests.start)!.date()
        event.endDate = event.startDate + 3600
        own(event)
        return event
    }()
    /// The same event a day earlier: all occurrences have one identifier.
    lazy var dayBefore: EKEvent = {
        let event = EKEvent(eventStore: self)
        object_setClass(event, Saved.self)
        event.title = "Day before"
        event.startDate = self.event.startDate - 86_400
        event.endDate = event.startDate + 3600
        own(event)
        return event
    }()
    lazy var reminder: EKReminder = {
        let reminder = EKReminder(eventStore: self)
        object_setClass(reminder, SavedReminder.self)
        reminder.title = "Milk"
        own(reminder)
        return reminder
    }()
    var spans: [EKSpan] = []
    var reminderSaves = 0
    var (resets, rollbacks) = (0, 0)
    var invitesOnRefresh = false
    var problem: (any Error)?

    override func calendars(for type: EKEntityType) -> [EKCalendar] { [home] }
    override func refreshSourcesIfNecessary() {}
    override func predicateForEvents(withStart: Date, end: Date, calendars: [EKCalendar]?) -> NSPredicate {
        NSPredicate(value: true)
    }
    override func events(matching predicate: NSPredicate) -> [EKEvent] { [dayBefore, event] }
    override func save(_ event: EKEvent, span: EKSpan) throws {
        if let problem { throw problem }
        spans.append(span)
    }
    override func remove(_ event: EKEvent, span: EKSpan) throws { try save(event, span: span) }
    override func calendarItem(withIdentifier identifier: String) -> EKCalendarItem? { reminder }
    override func save(_ reminder: EKReminder, commit: Bool) throws {
        if let problem { throw problem }
        reminderSaves += 1
    }
    override func fetchReminders(
        matching predicate: NSPredicate, completion: @escaping ([EKReminder]?) -> Void
    ) -> Any {
        completion([reminder])
        return 0
    }
    override func reset() { resets += 1 }
}

@Suite struct EventKitStoreTests {
    private nonisolated(unsafe) let kit = FakeEventKit()
    private var id: String { EventID.make("e", start: When(EntryServiceTests.start)!.date()) }

    @Test func onlyTheOneOccurrence() async throws {
        let store = EventKitStore(store: kit)
        _ = try await store.updateEvent(id, alert: .keep) { event in
            var event = event
            event.title = "Doctor"
            return event
        }
        try await store.deleteEvent(id) { _ in }
        #expect(kit.spans == [.thisEvent, .thisEvent])
    }

    @Test func alertsAreKeptReplacedOrRemoved() async throws {
        let store = EventKitStore(store: kit)
        kit.event.alarms = [EKAlarm(relativeOffset: -60), EKAlarm(relativeOffset: -120)]
        func offsets(after alert: AlertChange) async throws -> [TimeInterval] {
            _ = try await store.updateEvent(id, alert: alert) { $0 }
            return (kit.event.alarms ?? []).map(\.relativeOffset)
        }
        #expect(try await offsets(after: .keep).sorted() == [-120, -60])
        #expect(try await offsets(after: .minutesBefore(15)) == [-900])
        #expect(try await offsets(after: .remove) == [])
    }

    @Test func otherPeopleAreSeen() async throws {
        let store = EventKitStore(store: kit)
        try await store.deleteEvent(id) { #expect(!$0.hasOthers) }
        object_setClass(kit.event, FakeEventKit.Meeting.self)
        try await store.deleteEvent(id) { #expect($0.hasOthers) }
    }

    /// The request is cancelled after its checks and before it is saved.
    @Test func nothingIsSavedAfterACancel() async {
        let (store, id) = (EventKitStore(store: kit), id)
        let calendarID = kit.home.calendarIdentifier
        let start = When(EntryServiceTests.start)!
        let new = Event(calendarID: calendarID, title: "New", start: start, end: start)
        let work: [@Sendable () async throws -> Void] = [
            { _ = try await store.create(new, alertMinutes: nil) {} },
            { _ = try await store.updateEvent(id, alert: .keep) { $0 } },
            { try await store.deleteEvent(id) { _ in } },
            { _ = try await store.create(Reminder(listID: calendarID, title: "New")) {} },
            { _ = try await store.updateReminder("r") { $0 } },
        ]
        for work in work {
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                try await work()
            }
            await #expect(throws: CancellationError.self) { try await task.value }
        }
        #expect(kit.spans.isEmpty && kit.reminderSaves == 0)
    }

    @Test func theOccurrenceIsFoundByItsStart() async throws {
        let store = EventKitStore(store: kit)
        try await store.deleteEvent(id) { #expect($0.title == "Dentist") }
        let before = EventID.make("e", start: kit.dayBefore.startDate)
        try await store.deleteEvent(before) { #expect($0.title == "Day before") }
        let never = EventID.make("e", start: kit.event.startDate + 3600)
        await #expect(throws: DeviceError.gone) { try await store.deleteEvent(never) { _ in } }
        #expect(kit.spans.count == 2)
    }

    /// The check comes after all preparing, inside the store.
    @Test func aCreateIsCheckedBeforeItIsSaved() async {
        let store = EventKitStore(store: kit)
        let list = kit.home.calendarIdentifier
        let start = When(EntryServiceTests.start)!
        await #expect(throws: DeviceError.gone) {
            try await store.create(Event(calendarID: list, title: "New", start: start, end: start), alertMinutes: nil) {
                throw DeviceError.gone
            }
        }
        await #expect(throws: DeviceError.gone) {
            try await store.create(Reminder(listID: list, title: "New")) { throw DeviceError.gone }
        }
        #expect(kit.spans.isEmpty && kit.reminderSaves == 0)
    }

    @Test func aReminderWithoutAListIsSkipped() async throws {
        object_setClass(kit.reminder, FakeEventKit.Orphan.self)
        let store = EventKitStore(store: kit)
        #expect(try await store.reminders(lists: [kit.home.calendarIdentifier], done: false).isEmpty)
        await #expect(throws: DeviceError.gone) { try await store.updateReminder("r") { $0 } }
    }

    @Test func anInvitationFromAMomentAgoCounts() async throws {
        kit.invitesOnRefresh = true
        try await EventKitStore(store: kit).deleteEvent(id) { #expect($0.hasOthers) }
    }

    @Test func anUnknownCalendarIsNotAll() async throws {
        let store = EventKitStore(store: kit)
        let day = When("2027-03-01")!
        #expect(try await store.events(from: day, to: day, calendars: ["nope"]).isEmpty)
        #expect(try await store.reminders(lists: ["nope"], done: false).isEmpty)
        let home: Set = [kit.home.calendarIdentifier]
        #expect(try await store.events(from: day, to: day, calendars: home).count == 2)
        #expect(try await store.reminders(lists: home, done: false).count == 1)
    }

    /// Nothing of a change that failed may be saved with the next one.
    @Test func aFailedChangeLeavesNothingBehind() async {
        let (store, id) = (EventKitStore(store: kit), id)
        let calendarID = kit.home.calendarIdentifier
        let start = When(EntryServiceTests.start)!
        let new = Event(calendarID: calendarID, title: "New", start: start, end: start)
        let work: [@Sendable () async throws -> Void] = [
            { _ = try await store.create(new, alertMinutes: nil) {} },
            { try await store.deleteEvent(id) { _ in } },
            { _ = try await store.create(Reminder(listID: calendarID, title: "New")) {} },
            { _ = try await store.updateEvent(id, alert: .keep) { $0 } },
            { _ = try await store.updateReminder("r") { $0 } },
        ]
        // Surely refused, and a problem that says nothing about it.
        for (problem, isRefused) in [
            (EKError(.calendarReadOnly) as any Error, true), (EKError(.internalFailure), false),
        ] {
            kit.problem = problem
            (kit.resets, kit.rollbacks) = (0, 0)
            for (i, work) in work.enumerated() {
                do {
                    try await work()
                    Issue.record("not thrown")
                } catch {
                    #expect((error as? DeviceError)?.code == (isRefused ? .failed : nil))
                }
                #expect(kit.resets == min(i + 1, 3) && kit.rollbacks == max(i - 2, 0), "\(i)")
            }
        }
    }
}
