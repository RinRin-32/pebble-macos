@preconcurrency import EventKit
import Foundation
import PebbleProtocol
import Testing

@testable import PebbleApp

actor FakeStore: EntryStore {
    var hasAccess = true
    /// What the person answers when macOS asks.
    var answer = false
    var asked: [EntryKind] = []
    var events: [Event]
    var items: [Reminder]
    var writes = 0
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
    func events(from: When, to: When, calendars: Set<String>) -> [Event] { events }
    func create(_ event: Event, alertMinutes: Int?) -> Event {
        writes += 1
        return event
    }
    func updateEvent(_ id: String, alert: AlertChange, _ check: @Sendable (Event) throws -> Event) throws -> Event {
        guard let event = events.first(where: { $0.id == id }) else { throw DeviceError.gone }
        let new = try check(event)
        writes += 1
        self.alert = alert
        return new
    }
    func deleteEvent(_ id: String, _ check: @Sendable (Event) throws -> Void) throws {
        guard let event = events.first(where: { $0.id == id }) else { throw DeviceError.gone }
        try check(event)
        writes += 1
    }
    func reminders(lists: Set<String>, done: Bool) -> [Reminder] { items.filter { $0.done == done } }
    func create(_ reminder: Reminder) -> Reminder {
        writes += 1
        return reminder
    }
    func updateReminder(_ id: String, _ check: @Sendable (Reminder) throws -> Reminder) throws -> Reminder {
        guard let item = items.first(where: { $0.id == id }) else { throw DeviceError.gone }
        let new = try check(item)
        writes += 1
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
        let service = EntryService(store: store) { access }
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
    }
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
        return event
    }()
    var spans: [EKSpan] = []

    override func calendars(for type: EKEntityType) -> [EKCalendar] { [home] }
    override func refreshSourcesIfNecessary() {}
    override func predicateForEvents(withStart: Date, end: Date, calendars: [EKCalendar]?) -> NSPredicate {
        NSPredicate(value: true)
    }
    override func events(matching predicate: NSPredicate) -> [EKEvent] { [event] }
    override func save(_ event: EKEvent, span: EKSpan) throws { spans.append(span) }
    override func remove(_ event: EKEvent, span: EKSpan) throws { spans.append(span) }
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
            { _ = try await store.create(new, alertMinutes: nil) },
            { _ = try await store.updateEvent(id, alert: .keep) { $0 } },
            { try await store.deleteEvent(id) { _ in } },
        ]
        for work in work {
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                try await work()
            }
            await #expect(throws: CancellationError.self) { try await task.value }
        }
        #expect(kit.spans.isEmpty)
    }
}
