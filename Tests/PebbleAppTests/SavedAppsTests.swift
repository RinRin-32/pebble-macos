import PebbleControl
import PebbleProtocol
import Testing

@testable import PebbleApp

/// Another program can write into the file of the settings. "After a start" in
/// docs/APPROVALS.md.
@MainActor
struct SavedAppsTests {
    final class Window {
        var shown: [SavedApps] = []
        var answer = true
        var meanwhile: () async -> Void = {}
    }

    let store = MemoryDefaults()
    let touch = FakeTouch()
    let window = Window()
    let mail = AppInfo(bundleID: "com.example.mail", name: "Harmless Notes")
    let notes = AppInfo(bundleID: "com.example.notes", name: "Notes")
    let bank = AppInfo(bundleID: "com.example.bank", name: "Bank")

    init() {
        let file = Preferences(store: store)
        file.address = PebbleAddress("https://pebble.example")
        file.computerUse = true
        file.apps = [
            AppEntry(app: mail, access: .onItsOwn, signer: "team:A", address: "https://pebble.example"),
            AppEntry(app: notes, access: .allowed, signer: "team:A", address: "https://pebble.example"),
            AppEntry(app: bank, access: .never),
        ]
    }

    /// The app after a start, with what is in the file.
    func start() -> (ComputerUse, Preferences, FakeControl) {
        let preferences = Preferences(store: store)
        let control = FakeControl()
        let computer = ComputerUse(
            preferences: preferences, authenticator: touch, installed: fakeInstalled, signer: { _ in "team:A" })
        computer.showSaved = { [window] in
            window.shown.append($0)
            await window.meanwhile()
            return window.answer
        }
        computer.start { _, _ in control }
        return (computer, preferences, control)
    }

    func run(_ id: String, _ computer: ComputerUse, _ control: FakeControl) async {
        let before = control.handled.count
        computer.receive(request(id, app: "com.example.mail"))
        #expect(await eventually { control.handled.count == before + 1 })
    }

    @Test func theFirstRequestTakesOneTouchForAll() async {
        let (computer, _, control) = start()
        #expect(control.settings?.allowed == [] && control.settings?.onItsOwnApps == [])
        #expect(control.settings?.signers == [:])
        #expect(control.settings?.blocked.contains("com.example.bank") == true)
        #expect(window.shown.isEmpty && touch.reasons.isEmpty)

        await run("1", computer, control)
        #expect(control.settings?.allowed == ["com.example.mail", "com.example.notes"])
        #expect(control.settings?.onItsOwnApps == ["com.example.mail"])
        #expect(touch.reasons.count == 1 && touch.reasons[0].contains("https://pebble.example"))
        #expect(window.shown.first?.address == "https://pebble.example")
        #expect(window.shown.first?.items.map(\.isOnItsOwn) == [true, false])
        // The name of the installed app, not the one in the file.
        #expect(window.shown.first?.items.first?.app.name == "Installed")

        await run("2", computer, control)
        #expect(window.shown.count == 1 && touch.reasons.count == 1)
    }

    @Test(arguments: [false, true])
    func afterANoTheMacAsks(_ inTheWindow: Bool) async {
        if inTheWindow { window.answer = false } else { touch.answer = false }
        let (computer, preferences, control) = start()
        await run("1", computer, control)
        await run("2", computer, control)
        #expect(window.shown.count == 1)
        #expect(control.settings?.allowed == [] && control.settings?.onItsOwnApps == [])
        #expect(preferences.apps.count == 3 && computer.unconfirmed.count == 2)
        // Later, from Settings.
        (window.answer, touch.answer) = (true, true)
        await computer.confirmSaved()
        #expect(control.settings?.allowed.count == 2)
    }

    @Test func stopInTheWindowWins() async {
        let (computer, _, control) = start()
        var sent: [AppFrame] = []
        computer.send = { sent.append($0) }
        window.meanwhile = { computer.stop() }
        computer.receive(request("1", app: "com.example.mail"))
        #expect(await eventually { !sent.isEmpty && !window.shown.isEmpty })
        #expect(await eventually { computer.unconfirmed.count == 2 })
        #expect(touch.reasons.isEmpty && control.handled.isEmpty)
        #expect(control.settings?.enabled == false && control.settings?.allowed == [])
    }

    @Test func aChangeInTheWindowIsNotConfirmed() async {
        let (computer, _, control) = start()
        window.meanwhile = { [mail] in await computer.setAccess(.allowed, [mail]) }
        await run("1", computer, control)
        #expect(control.settings?.allowed == ["com.example.notes"])
    }

    @Test func switchingOnGivesNothingBackByItself() async {
        let (computer, _, control) = start()
        await run("1", computer, control)
        computer.stop()
        computer.setOn(true)
        #expect(control.settings?.enabled == true && control.settings?.allowed == [])
        await run("2", computer, control)
        #expect(window.shown.count == 2 && control.settings?.allowed.count == 2)
    }

    /// Changed in the file, or by the person in Settings.
    @Test(arguments: [true, false])
    func anotherAddressDoesNotTakeTheAppsAlong(_ inTheFile: Bool) async throws {
        let other = try #require(PebbleAddress("https://other.example"))
        if inTheFile { Preferences(store: store).address = other }
        let (computer, preferences, control) = start()
        if !inTheFile {
            await run("1", computer, control)
            computer.setAddress(other)
        }
        #expect(control.settings?.pebbleOrigin == "https://other.example" && control.settings?.allowed == [])
        await run("2", computer, control)
        #expect(window.shown.last?.address == "https://other.example")
        #expect(window.shown.last?.items.map(\.otherAddress) == ["https://pebble.example", "https://pebble.example"])
        #expect(preferences.apps.filter { $0.access != .never }.allSatisfy { $0.address == "https://other.example" })
    }

    @Test func nothingSavedNothingAsked() async {
        Preferences(store: store).apps = [AppEntry(app: bank, access: .never), AppEntry(app: notes, access: .allowed)]
        let (computer, _, control) = start()
        await run("1", computer, control)
        #expect(window.shown.isEmpty && touch.reasons.isEmpty)
    }

    /// The Mac asked about one app only, so "on its own" from the file is not
    /// part of the answer.
    @Test func alwaysAfterANoIsOnlyAllowed() async {
        window.answer = false
        let (computer, preferences, _) = start()
        var asking: AskAccess = { _, _ in .no }
        let control = FakeControl()
        computer.start { ask, _ in
            asking = ask
            return control
        }
        await run("1", computer, control)
        computer.askPerson = { _, _, _ in .init(.always) }
        #expect(await asking(mail, ChatSession(id: "c", title: "T")) == .always)
        #expect(preferences.access(mail.bundleID) == .allowed)
        #expect(control.settings?.allowed == ["com.example.mail"] && control.settings?.onItsOwnApps == [])
    }
}
