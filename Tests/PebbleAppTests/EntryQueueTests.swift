import Foundation
import PebbleProtocol
import Testing

@testable import PebbleApp

/// Stands in for `EntryService`. Works until it is told to go on, and only then
/// says whether it had saved. Notices a cancel, but does not end because of it.
private actor SlowEntries {
    private var reply: CheckedContinuation<Bool, Never>?
    private(set) var started: [String] = []
    private(set) var wasCancelled = false

    func handle(_ request: DeviceRequest) async -> Result<JSONValue, DeviceError> {
        started.append(request.id)
        let saved = await withCheckedContinuation { reply = $0 }
        wasCancelled = Task.isCancelled
        return saved ? .success(["event": [:]]) : .failure(DeviceError(.failed, "Cancelled"))
    }
    func finish(saved: Bool) {
        reply?.resume(returning: saved)
        reply = nil
    }
}

/// Calendar and reminders in the queue they share with computer use.
@MainActor
struct EntryQueueTests {
    let control = FakeControl()
    let computer = ComputerUse(
        preferences: freshPreferences(), authenticator: FakeTouch(), installed: fakeInstalled,
        signer: { _ in "team:A" })
    private let entries = SlowEntries()
    private final class Sent { var frames: [AppFrame] = [] }
    private let sent = Sent()

    init() {
        computer.start { [control] _, _ in control }
        computer.send = { [sent] in sent.frames.append($0) }
        computer.handleEntry = { [entries] in await entries.handle($0) }
    }

    /// `id ok`, `id code` or `stopped chat`, in the order they were sent.
    private var answers: [String] {
        sent.frames.compactMap {
            switch $0 {
            case .result(let id, .success): "\(id) ok"
            case .result(let id, .failure(let error)): "\(id) \(error.code.rawValue)"
            case .stopped(let chat): "stopped \(chat)"
            default: nil
            }
        }
    }

    private func started(_ id: String) async {
        for _ in 0..<2000 where await entries.started.last != id { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await entries.started.last == id)
    }

    @Test func worksWithComputerUseOffAndStopped() async {
        for (i, prepare) in [{}, { computer.setOn(true) }, { computer.stop() }].enumerated() {
            prepare()
            computer.receive(request("\(i)", .calendarList))
            await started("\(i)")
            await entries.finish(saved: true)
            #expect(await eventually { answers.contains("\(i) ok") })
        }
        // It is no computer use: no Stop in the menu bar, nothing in the panel.
        #expect(computer.active.isEmpty && computer.live == nil && control.handled.isEmpty)
    }

    @Test func oneAtATimeWithComputerUse() async {
        computer.setOn(true)
        computer.receive(request("1", .calendarList))
        computer.receive(request("2", .listApps))
        await started("1")
        #expect(control.handled.isEmpty)
        await entries.finish(saved: true)
        #expect(await eventually { answers == ["1 ok", "2 ok"] })
    }

    @Test func switchingComputerUseOffLeavesItAlone() async {
        computer.setOn(true)
        computer.receive(request("1", .calendarCreate))
        computer.receive(request("2", .observe))
        computer.receive(request("3", .calendarList))
        await started("1")
        computer.setOn(false)
        #expect(answers == ["2 off"])
        await entries.finish(saved: true)
        await started("3")
        await entries.finish(saved: true)
        #expect(await eventually { answers == ["2 off", "1 ok", "3 ok"] })
        #expect(await !entries.wasCancelled)
    }

    /// Pebble reads every error of the calendar as "not done".
    @Test(arguments: [true, false])
    func stopWaitsForWhatMayBeSaved(_ isSaved: Bool) async {
        computer.receive(request("1", .calendarCreate))
        computer.receive(request("2", .calendarDelete))
        await started("1")
        computer.stop()
        #expect(answers == ["2 stopped"])
        await entries.finish(saved: isSaved)
        #expect(await eventually { answers == ["2 stopped", isSaved ? "1 ok" : "1 stopped"] })
        #expect(await entries.wasCancelled)
        #expect(await entries.started == ["1"])
    }

    @Test func stopEndsReadingAtOnce() async {
        computer.receive(request("1", .calendarEvents))
        await started("1")
        computer.stop()
        #expect(answers == ["1 stopped"])
        await entries.finish(saved: true)
    }

    /// `stopped` for the chat would be taken as the answer to the change.
    @Test func theChatIsCalledStoppedAfterTheAnswer() async {
        computer.setOn(true)
        computer.receive(request("0", .observe))
        computer.receive(request("9", chat: "other", .observe))
        #expect(await eventually { answers == ["0 ok", "9 ok"] })
        computer.receive(request("1", .calendarUpdate))
        await started("1")
        computer.stop()
        #expect(answers.dropFirst(2) == ["stopped other"])
        await entries.finish(saved: true)
        #expect(await eventually { answers.dropFirst(2) == ["stopped other", "1 ok", "stopped c"] })
    }

    @Test(arguments: [true, false])
    func lessAccessWaitsForWhatMayBeSaved(_ isSaved: Bool) async {
        computer.receive(request("1", .reminderComplete))
        await started("1")
        computer.endEntry(.reduced)
        #expect(answers.isEmpty)
        await entries.finish(saved: isSaved)
        #expect(await eventually { answers == [isSaved ? "1 ok" : "1 off"] })
    }

    /// `timeout` means "may have been done", so it need not wait.
    @Test func timeoutAndCancel() async {
        computer.receive(request("1", .calendarCreate, within: .milliseconds(20)))
        #expect(await eventually { answers == ["1 timeout"] })
        await started("1")
        await entries.finish(saved: true)
        computer.receive(request("2", .calendarCreate))
        await started("2")
        computer.cancel("2")
        await entries.finish(saved: true)
        computer.receive(request("3", .calendarList))
        await started("3")
        await entries.finish(saved: true)
        #expect(await eventually { answers == ["1 timeout", "3 ok"] })
    }

    @Test func aLostConnectionEndsIt() async {
        computer.receive(request("1", .calendarCreate))
        await started("1")
        computer.disconnected()
        await entries.finish(saved: true)
        computer.receive(request("2", .calendarList))
        await started("2")
        #expect(answers.isEmpty)
        #expect(await entries.wasCancelled)
        await entries.finish(saved: true)
    }
}

@MainActor
struct EntriesTests {
    let defaults = MemoryDefaults()

    @Test func offAtFirstAndMacOSIsNotAsked() async {
        let store = FakeStore()
        await store.set(hasAccess: false)
        let entries = Entries(store: store, defaults: defaults)
        #expect(entries.access == Access())
        await entries.refresh()
        #expect(await store.asked.isEmpty)
        #expect(entries.granted.isEmpty && entries.lists.values.allSatisfy(\.isEmpty))
    }

    @Test(arguments: EntryKind.allCases)
    func macOSAsksWhenOneIsSwitchedOn(_ kind: EntryKind) async {
        let store = FakeStore()
        await store.set(hasAccess: false, answer: true)
        let entries = Entries(store: store, defaults: defaults)
        await entries.setOn(true, kind)
        #expect(await store.asked == [kind])
        #expect(entries.access.isOn(kind) && !entries.access.changes && entries.access.picked(kind).isEmpty)
        #expect(entries.granted.contains(kind) && entries.lists[kind]?.count == 3)
        await entries.setOn(false, kind)
        #expect(await store.asked == [kind])
        #expect(entries.lists[kind] == [])
    }

    @Test func aChangedPermissionIsNoticed() async {
        let store = FakeStore()
        await store.set(hasAccess: false)
        let entries = Entries(store: store, defaults: defaults)
        await entries.setOn(true, .event)
        #expect(entries.granted.isEmpty)
        await store.set(hasAccess: true)
        await entries.refresh(lists: false)
        #expect(entries.granted.contains(.event) && entries.lists[.event]?.count == 3)
        await store.set(hasAccess: false)
        await entries.refresh(lists: false)
        #expect(entries.granted.isEmpty && entries.lists[.event] == [])
    }

    @Test func survivesARestartAndIsForgotten() async {
        let entries = Entries(store: FakeStore(), defaults: defaults)
        await entries.setOn(true, .reminder)
        entries.setPicked(true, .reminder, "home")
        entries.setPicked(true, .event, "x")
        entries.access.changes = true
        let again = Entries(store: FakeStore(), defaults: defaults)
        #expect(again.access == Access(reminders: true, changes: true, calendarIDs: ["x"], listIDs: ["home"]))
        again.forget()
        #expect(Entries(store: FakeStore(), defaults: defaults).access == Access())
    }

    @Test func lessAccessIsNoticed() {
        let all = Access(calendar: true, reminders: true, changes: true, calendarIDs: ["a", "b"], listIDs: ["c"])
        #expect(!all.isReduced(from: all) && !all.isReduced(from: Access()) && Access().isReduced(from: all))
        let entries = Entries(store: FakeStore(), defaults: defaults)
        var count = 0
        entries.accessReduced = { count += 1 }
        for change: (inout Access) -> Void in [
            { $0.calendar = false }, { $0.reminders = false }, { $0.changes = false },
            { $0.calendarIDs = ["a", "d"] }, { $0.listIDs = [] },
        ] {
            entries.access = all
            let before = count
            change(&entries.access)
            #expect(count == before + 1, "\(entries.access)")
        }
    }

    /// Pebble ignores what a device offers that is not `enabled`.
    @Test func offersOnlyWhatIsOnAndAllowed() {
        func status(_ computer: Bool, _ access: Access, _ granted: Set<EntryKind>, screen: Bool = true) -> DeviceStatus
        {
            DeviceStatus(
                computerIsOn: computer, screen: screen, accessibility: true, approves: true, entries: access,
                granted: granted)
        }
        let both = Access(calendar: true, reminders: true)
        #expect(status(true, both, [.event, .reminder]).capabilities == ["computer", "calendar", "reminders"])
        let calendar = status(false, both, [.event])
        #expect(calendar.enabled && calendar.capabilities == ["calendar"])
        #expect(
            calendar.permissions == [
                "screen": true, "accessibility": true, "calendar": true, "reminders": false, "changes": false,
            ])
        #expect(status(true, both, [.reminder], screen: false).capabilities == ["reminders"])
        #expect(status(true, Access(), [.event]).capabilities == ["computer"])
        #expect(!status(false, Access(), [.event, .reminder]).enabled)
        #expect(!status(false, both, []).enabled)
        #expect(status(true, both, [], screen: false).enabled)
    }
}

/// Without these a signed app is refused by macOS, without a question.
@Test func theAppMayAskForTheCalendar() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    func plist(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: root.appending(path: "scripts/\(name).plist"))
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }
    #expect(try plist("entitlements")["com.apple.security.personal-information.calendars"] as? Bool == true)
    for kind in ["Calendars", "Reminders"] {
        #expect(try (plist("Info")["NS\(kind)FullAccessUsageDescription"] as? String)?.isEmpty == false)
    }
}
