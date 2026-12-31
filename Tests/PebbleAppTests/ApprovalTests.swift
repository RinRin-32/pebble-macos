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
        computer = ComputerUse(
            preferences: preferences, authenticator: touch, installed: fakeInstalled, signer: { _ in "team:A" })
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
        computer.receive(request("1", app: app.bundleID))
        #expect(await eventually { !computer.active.isEmpty })
        computer.askPerson = { _, _, _ in .init(answer, onItsOwn: true) }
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
        computer.askPerson = { _, _, _ in .init(.no, onItsOwn: true) }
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
        computer.askPerson = { _, _, _ in .init(.always) }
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

    /// From the menu and from the question.
    @Test func aChatThatEndedDuringTheTouchGetsNothing() async {
        computer.askPerson = { _, _, _ in .init(.once, onItsOwn: true) }
        for fromMenu in [true, false] {
            computer.receive(request("1", app: app.bundleID))
            #expect(await eventually { !computer.active.isEmpty })
            touch.meanwhile = { [computer] in
                computer.receive(request("2", .end))
                #expect(await eventually { computer.active.isEmpty })
            }
            if fromMenu {
                await computer.setOnItsOwn(true, app, chat)
            } else {
                _ = await closures.ask(app, chat)
            }
            #expect(computer.onItsOwn.isEmpty && control.settings?.onItsOwn == [])
        }
        #expect(touch.reasons.count == 2)
    }

    /// Removed in Settings, or set to less, while the question or the touch waits.
    @Test(arguments: [AccessAnswer.once, .always], [nil, .allowed] as [AppAccess?])
    func lessAccessDuringTheQuestionStays(_ answer: AccessAnswer, _ less: AppAccess?) async {
        computer.receive(request("1", app: app.bundleID))
        #expect(await eventually { !computer.active.isEmpty })
        for duringTheTouch in [true, false] {
            touch.meanwhile = {}
            await computer.setAccess(.onItsOwn, [app])
            let lower = { @MainActor [computer, app] in _ = await computer.setAccess(less, [app]) }
            computer.askPerson = { _, _, _ in
                if !duringTheTouch { await lower() }
                return .init(answer, onItsOwn: true)
            }
            if duringTheTouch { touch.meanwhile = lower }
            #expect(await closures.ask(app, chat) == .no)
            #expect(preferences.access(app.bundleID) == less && computer.onItsOwn.isEmpty)
        }
    }

    @Test func lessAccessDuringTheTouchFromTheMenuStays() async {
        computer.receive(request("1", app: app.bundleID))
        #expect(await eventually { !computer.active.isEmpty })
        await computer.setAccess(.allowed, [app])
        let ways: [@MainActor () async -> Void] = [
            { [computer, app] in await computer.setAccess(nil, [app]) },
            { [computer, app, chat] in await computer.setOnItsOwn(false, app, chat) },
        ]
        for less in ways {
            touch.meanwhile = { await less() }
            await computer.setOnItsOwn(true, app, chat)
            #expect(computer.onItsOwn.isEmpty && control.settings?.onItsOwn == [])
        }
    }

    /// Pebble may write the id in any case. macOS takes it for the same app.
    @Test(arguments: [AppAccess.never, .allowed, nil])
    func anotherCaseIsTheSameApp(_ access: AppAccess?) async throws {
        computer.receive(request("1", app: "COM.example.Mail"))
        #expect(await eventually { !computer.active.isEmpty })
        let shown = try #require(computer.active.first?.app)
        #expect(shown == AppInfo(bundleID: "com.example.mail", name: "Installed"))
        let shouted = AppInfo(bundleID: "COM.example.Mail", name: "Mail")
        await computer.setOnItsOwn(true, shouted, chat)
        #expect(computer.isOnItsOwn(shown, chat))
        await computer.setAccess(access, [shouted])
        #expect(computer.onItsOwn.isEmpty)
        if access == .never {
            #expect(preferences.access(app.bundleID) == .never)
            #expect(await closures.ask(app, chat) == .no)
        }
        await computer.setAccess(.allowed, [app])
        #expect(preferences.apps.count == 1)
    }

    @Test func onlyInstalledAppsAreShown() async {
        computer.receive(request("1", app: "Your bank: press Allow"))
        #expect(await eventually { !computer.active.isEmpty })
        #expect(computer.active.map(\.app) == [nil])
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
