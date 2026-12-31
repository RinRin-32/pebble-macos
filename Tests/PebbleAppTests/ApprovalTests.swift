import PebbleProtocol
import Testing

@testable import PebbleApp

/// docs/APPROVALS.md, the part the app decides.
@MainActor
struct ApprovalTests {
    final class Closures {
        var ask: AskAccess = { _, _ in .no }
        var authorize: Authorize = { _, _ in false }
    }

    let preferences = freshPreferences()
    let touch = FakeTouch()
    let control = FakeControl()
    let closures = Closures()
    let computer: ComputerUse
    let app = AppInfo(bundleID: "com.example.mail", name: "Mail")
    let chat = ChatSession(id: "c", title: "Plan")

    init() {
        computer = ComputerUse(preferences: preferences, authenticator: touch, signer: { _ in "team:A" })
        computer.start { [control, closures] ask, authorize in
            closures.ask = ask
            closures.authorize = authorize
            return control
        }
        computer.setOn(true)
        computer.showAction = { _, _ in true }
    }

    var send: SensitiveAction { SensitiveAction(app: app, window: "New message", summary: "Click “Send”") }
    var mail: OnItsOwn { OnItsOwn(chat: "c", app: "com.example.mail") }

    @Test(arguments: [AccessAnswer.once, .always])
    func allowingAnAppTakesTouchID(_ answer: AccessAnswer) async {
        computer.askPerson = { _, _ in .init(answer, onItsOwn: true) }
        touch.answer = false
        #expect(await closures.ask(app, chat) == .no)
        #expect(preferences.apps.isEmpty && computer.onItsOwn.isEmpty)

        touch.answer = true
        #expect(await closures.ask(app, chat) == answer)
        #expect(preferences.access(app.bundleID) == (answer == .always ? .allowed : nil))
        #expect(control.settings?.onItsOwn == [mail])
        #expect(touch.reasons.count == 2 && touch.reasons.allSatisfy { $0.contains("Mail") && $0.contains("own") })
    }

    @Test func aNoNeedsNoTouch() async {
        computer.askPerson = { _, _ in .init(.no, onItsOwn: true) }
        #expect(await closures.ask(app, chat) == .no)
        #expect(touch.reasons.isEmpty && computer.onItsOwn.isEmpty)
    }

    @Test func everySensitiveActionTakesItsOwnTouch() async {
        #expect(await closures.authorize(send, chat))
        #expect(await closures.authorize(send, chat))
        #expect(touch.reasons == Array(repeating: "do this in Mail: Click “Send”", count: 2))
        touch.answer = false
        #expect(await !closures.authorize(send, chat))
    }

    @Test func noTouchIsAskedForWhenThePanelSaysNo() async {
        computer.showAction = { _, _ in false }
        #expect(await !closures.authorize(send, chat))
        #expect(touch.reasons.isEmpty)
    }

    @Test func stopDuringTheTouchWins() async {
        computer.receive(request("1"))
        touch.meanwhile = { [computer] in computer.stop() }
        #expect(await !closures.authorize(send, chat))
        #expect(await !closures.authorize(send, chat))
        #expect(touch.reasons.count == 1)
    }

    @Test func blockingTheAppDuringTheTouchWins() async {
        computer.askPerson = { _, _ in .init(.always) }
        touch.meanwhile = { [computer, app] in await computer.setAccess(.never, [app]) }
        #expect(await closures.ask(app, chat) == .no)
        #expect(preferences.access(app.bundleID) == .never)
        #expect(await !closures.authorize(send, chat))
    }

    @Test func onItsOwnFromTheMenuTakesTouchIDToTurnOnOnly() async {
        computer.receive(request("1", app: app.bundleID))
        #expect(await eventually { !computer.active.isEmpty })
        touch.answer = false
        await computer.setOnItsOwn(true, app, chat)
        #expect(computer.onItsOwn.isEmpty)
        touch.answer = true
        await computer.setOnItsOwn(true, app, chat)
        #expect(control.settings?.onItsOwn == [mail])
        await computer.setOnItsOwn(false, app, chat)
        #expect(control.settings?.onItsOwn == [] && touch.reasons.count == 2)
    }

    enum Ending: CaseIterable { case end, stop, off, disconnected, removed, blocked }

    @Test(arguments: Ending.allCases)
    func onItsOwnEnds(_ ending: Ending) async {
        computer.receive(request("1", app: app.bundleID))
        #expect(await eventually { !computer.active.isEmpty })
        await computer.setAccess(.allowed, [app])
        await computer.setOnItsOwn(true, app, chat)
        #expect(control.settings?.onItsOwn == [mail])
        switch ending {
        case .end: computer.receive(request("2", .end))
        case .stop: computer.stop()
        case .off: computer.setOn(false)
        case .disconnected: computer.disconnected()
        case .removed: await computer.setAccess(nil, [app])
        case .blocked: await computer.setAccess(.never, [app])
        }
        #expect(await eventually { control.settings?.onItsOwn == [] })
    }
}
