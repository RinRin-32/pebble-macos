import Foundation
import PebbleKit
import PebbleProtocol
import Testing

@testable import PebbleApp

@MainActor
struct ComputerUseTests {
    final class Sent { var frames: [AppFrame] = [] }
    let preferences = freshPreferences()
    let sent = Sent()
    let touch = FakeTouch()

    func make(_ control: FakeControl, on: Bool = true) -> ComputerUse {
        let computer = ComputerUse(
            preferences: preferences, authenticator: touch, installed: fakeInstalled, signer: { _ in "team:A" })
        computer.send = { [sent] in sent.frames.append($0) }
        computer.start { _, _ in control }
        if on { computer.setOn(true) }
        return computer
    }

    func errors() -> [String: ErrorCode] {
        var codes: [String: ErrorCode] = [:]
        for case .result(let id, .failure(let error)) in sent.frames { codes[id] = error.code }
        return codes
    }

    @Test func offByDefault() {
        let control = FakeControl()
        let computer = make(control, on: false)
        #expect(control.settings?.enabled == false)
        computer.receive(request("1"))
        #expect(errors() == ["1": .off])
        #expect(control.handled.isEmpty && computer.active.isEmpty)
    }

    @Test func oneAtATimeInOrder() async {
        let control = FakeControl()
        let computer = make(control)
        for i in 1...5 { computer.receive(request("\(i)")) }
        #expect(await eventually { sent.frames.count == 5 })
        #expect(
            sent.frames
                == (1...5).map { .result(id: "\($0)", .success(.object(["echo": .string("\($0)")]))) })
    }

    @Test func endFinishesTheChat() async {
        let computer = make(FakeControl())
        computer.receive(request("1", app: "com.example.a"))
        #expect(await eventually { sent.frames.count == 1 })
        #expect(computer.active.map(\.app?.bundleID) == ["com.example.a"])
        computer.receive(request("2", .end))
        #expect(await eventually { sent.frames.count == 2 })
        #expect(computer.active.isEmpty)
    }

    @Test func openingAnAppReachesTheControlAndShowsInTheMenu() async {
        let control = FakeControl()
        let computer = make(control)
        computer.receive(request("1", chat: "a", .open, app: "com.example.a"))
        #expect(await eventually { control.handled == ["a:open"] })
        #expect(computer.active.map(\.app?.bundleID) == ["com.example.a"])
    }

    @Test func stopHoldsForEveryChatUntilSwitchedOnAgain() async {
        let control = FakeControl(slow: true)
        let computer = make(control)
        computer.receive(request("1", chat: "a"))
        computer.receive(request("2", chat: "b"))
        #expect(await eventually { control.handled == ["a:observe"] })

        computer.stop()
        // The rules changed and every answer went out before stop() returned.
        #expect(control.settings?.enabled == false && !computer.isOn)
        #expect(errors() == ["1": .stopped, "2": .stopped])
        #expect(sent.frames.suffix(2) == [.stopped(chat: "a"), .stopped(chat: "b")])
        #expect(computer.active.isEmpty)
        #expect(await eventually { control.cancelled == 1 })

        computer.disconnected()
        computer.receive(request("3", chat: "a"))
        computer.receive(request("4", chat: "new"))
        #expect(errors()["3"] == .stopped && errors()["4"] == .stopped)
        computer.setOn(true)
        computer.receive(request("5", chat: "a"))
        #expect(await eventually { control.handled.last == "a:observe" && control.handled.count == 2 })
    }

    @Test func stopWorksWithNothingListed() {
        let control = FakeControl()
        let computer = make(control)
        computer.stop()
        computer.receive(request("1"))
        #expect(errors() == ["1": .stopped] && control.handled.isEmpty)
        #expect(sent.frames.count == 1)
    }

    /// The end of a chat's access must not get lost behind Stop.
    @Test func stopKeepsTheEndOfLostChats() async {
        let control = FakeControl(slow: true)
        let computer = make(control)
        for chat in ["a", "b"] {
            computer.receive(request("1\(chat)", chat: chat))
            #expect(await eventually { control.handled.last == "\(chat):observe" })
            computer.cancel("1\(chat)")
        }
        computer.disconnected()
        computer.stop()
        #expect(await eventually { control.handled.suffix(2) == ["a:end", "b:end"] })
        #expect(sent.frames.isEmpty)
    }

    @Test func switchingOffAnswersEverything() async {
        let control = FakeControl(slow: true)
        let computer = make(control)
        computer.receive(request("1"))
        computer.receive(request("2"))
        computer.setOn(false)
        #expect(control.settings?.enabled == false)
        #expect(errors() == ["1": .off, "2": .off])
    }

    /// The first one may already have clicked, the second one did nothing.
    @Test func switchingOffWhileSomethingIsDone() async {
        let control = FakeControl(slow: true)
        let computer = make(control)
        computer.receive(request("1", .click))
        computer.receive(request("2", .click))
        #expect(await eventually { control.handled == ["c:click"] })
        computer.setOn(false)
        #expect(errors() == ["1": .failed, "2": .off])
    }

    @Test func timeoutAndCancel() async {
        let control = FakeControl(slow: true)
        let computer = make(control)
        computer.receive(request("1", within: .milliseconds(50)))
        computer.receive(request("2"))
        #expect(await eventually { errors()["1"] == .timeout })
        #expect(await eventually { control.handled.count == 2 })
        computer.cancel("2")
        #expect(await eventually { control.cancelled == 2 })
        #expect(sent.frames.count == 1)
    }

    @Test func lostConnectionEndsTheChats() async {
        let control = FakeControl(slow: true)
        let computer = make(control)
        computer.receive(request("1", chat: "a"))
        #expect(await eventually { control.handled.count == 1 })
        computer.disconnected()
        #expect(await eventually { control.handled == ["a:observe", "a:end"] })
        #expect(sent.frames.isEmpty && computer.active.isEmpty)
    }

    @Test func placesAndHomeAreNotForTheMac() {
        let computer = make(FakeControl())
        for action in [Action.locationGet, .placesSearch, .homeList, .homeSet, .homeScene] {
            computer.receive(request(action.rawValue, action))
            #expect(errors()[action.rawValue] == .unsupported)
        }
    }

    @Test func alwaysIsRememberedAndBlockedIsNeverAsked() async {
        let computer = ComputerUse(
            preferences: preferences, authenticator: touch, installed: fakeInstalled, signer: { _ in "team:A" })
        computer.send = { [sent] in sent.frames.append($0) }
        var asked: [String] = []
        computer.askPerson = { app, _, _ in
            asked.append(app.bundleID)
            return .init(.always)
        }
        computer.start { ask, _ in FakeControl(ask: ask) }
        computer.setOn(true)
        computer.receive(request("1", app: "com.example.a"))
        #expect(await eventually { sent.frames.count == 1 })
        #expect(preferences.access("com.example.a") == .allowed)

        await computer.setAccess(.never, [AppInfo(bundleID: "com.example.a", name: "A")])
        computer.receive(request("2", app: "com.example.a"))
        computer.receive(request("3", app: Preferences.ownBundleID))
        #expect(await eventually { sent.frames.count == 3 })
        #expect(errors() == ["2": .denied, "3": .denied])
        #expect(asked == ["com.example.a"])
    }

    @Test func anAnswerAfterStopCountsAsNo() async {
        let computer = ComputerUse(
            preferences: preferences, authenticator: touch, installed: fakeInstalled, signer: { _ in "team:A" })
        computer.askPerson = { _, _, _ in
            computer.stop()
            return .init(.always)
        }
        computer.start { ask, _ in FakeControl(ask: ask) }
        computer.setOn(true)
        computer.receive(request("1", app: "com.example.a"))
        #expect(await eventually { preferences.isStopped })
        #expect(preferences.apps.isEmpty)
    }
}

@Test func theMenuBarShowsAnActiveChatWithStop() {
    let idle = MenuBarLook(isActive: false)
    let active = MenuBarLook(isActive: true)
    #expect(active.symbol != idle.symbol && active.label != idle.label)
    #expect(active.hasStopButton && !idle.hasStopButton)
}

@MainActor @Test func preferencesSurviveARestart() {
    let store = MemoryDefaults()
    let first = Preferences(store: store)
    #expect(!first.computerUse && first.address == nil)
    first.address = PebbleAddress("https://pebble.example")
    first.computerUse = true
    first.isStopped = true
    first.apps = [AppEntry(app: AppInfo(bundleID: "com.example.bank", name: "Bank"), access: .never)]
    let second = Preferences(store: store)
    #expect(second.deviceID == first.deviceID && second.address == first.address)
    #expect(second.computerUse && second.isStopped && !second.controlSettings().enabled)
    #expect(second.controlSettings().blocked.contains("com.example.bank"))
}

private let bank = #"{"bundleID":"com.example.bank","name":"Bank"}"#

/// The list, and the list of blocked apps that came before it.
@MainActor
@Test(arguments: [
    ("apps", #"[{"app":\#(bank),"access":"never"},{"app":\#(bank),"access":"perhaps"}]"#, 1),
    ("apps", "[", 0), ("apps", "7", 0),
    ("blockedApps", #"[\#(bank),{"name":"?"}]"#, 1), ("blockedApps", "[", 0),
])
func damagedListsSwitchComputerUseOff(_ key: String, _ stored: String, _ good: Int) {
    let store = MemoryDefaults()
    store.set(true, forKey: "computerUse")
    store.set(Data(stored.utf8), forKey: key)
    let preferences = Preferences(store: store)
    #expect(preferences.listsAreDamaged && !preferences.computerUse)
    #expect(preferences.apps.map(\.access) == Array(repeating: .never, count: good))
    #expect(store.data(forKey: key) == Data(stored.utf8))

    ComputerUse(preferences: preferences, authenticator: FakeTouch()).setOn(true)
    #expect([key, key + ".damaged"].contains { store.data(forKey: $0) == Data(stored.utf8) })
    let next = Preferences(store: store)
    #expect(!next.listsAreDamaged && next.computerUse && next.apps == preferences.apps)
}

@MainActor @Test func appsBlockedBeforeTheListStayBlocked() {
    let store = MemoryDefaults()
    store.set(Data("[\(bank)]".utf8), forKey: "blockedApps")
    let preferences = Preferences(store: store)
    #expect(preferences.controlSettings().blocked.contains("com.example.bank"))
    preferences.apps = []
    #expect(Preferences(store: store).apps.isEmpty)
}
