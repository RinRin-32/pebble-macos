import AppKit
import PebbleProtocol
import Testing
import os

@testable import PebbleApp

private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let app = AppInfo(bundleID: "com.example.a", name: "A")

/// Does not notice that it was cancelled, and answers with a picture.
private final class LateControl: DeviceControl {
    private let state = OSAllocatedUnfairLock<(reply: CheckedContinuation<Void, Never>?, handled: Int)>(
        uncheckedState: (nil, 0))
    var isWaiting: Bool { state.withLock { $0.reply != nil } }
    var handled: Int { state.withLock { $0.handled } }
    func answer() { state.withLock { $0.reply }?.resume() }
    func update(_ settings: ControlSettings) {}
    func handle(_ request: DeviceRequest) async -> Result<JSONValue, DeviceError> {
        state.withLock { $0.handled += 1 }
        if request.action == .observe {
            await withCheckedContinuation { reply in state.withLock { $0.reply = reply } }
        }
        return .success(.object(["screenshot": .string(Data("late".utf8).base64EncodedString())]))
    }
}

@MainActor
struct LivePanelTests {
    /// Answers like the control, with a picture.
    final class PictureControl: DeviceControl {
        func update(_ settings: ControlSettings) {}
        func handle(_ request: DeviceRequest) async -> Result<JSONValue, DeviceError> {
            if request.params["fail"] != nil { return .failure(DeviceError(.blocked, "No.")) }
            var data: [String: JSONValue] = [:]
            if request.params["blind"] == nil {
                data["screenshot"] = .string(Data(request.id.utf8).base64EncodedString())
            }
            data["app"] = request.params["answers"]
            return .success(.object(data))
        }
    }

    let computer = ComputerUse(
        preferences: freshPreferences(), authenticator: FakeTouch(), installed: fakeInstalled, signer: { _ in "team:A" }
    )

    init() {
        computer.start { _, _ in PictureControl() }
        computer.setOn(true)
    }

    func run(_ id: String, chat: String = "c", _ action: Action, _ params: [String: String] = [:]) async {
        var answered = false
        computer.send = { _ in answered = true }
        computer.receive(
            DeviceRequest(
                id: id, session: ChatSession(id: chat, title: "T"), action: action,
                params: .object(params.mapValues(JSONValue.string)),
                deadline: .now + .seconds(30)))
        #expect(await eventually { answered })
    }

    @Test func showsThePictureTheAgentGot() async {
        #expect(computer.live == nil)
        await run("no", .observe, ["app": "com.example.a", "fail": "yes"])
        #expect(computer.live == nil)
        await run("one", .observe, ["app": "com.example.a"])
        #expect(computer.live?.picture == Data("one".utf8) && computer.live?.app.bundleID == "com.example.a")
        #expect(computer.live?.text == "Looked at the window")
        await run("two", .click)
        #expect(computer.live?.picture == Data("two".utf8) && computer.live?.text == "Step 1: clicked")
        // The last one stays until the next.
        await run("three", .type, ["blind": "yes"])
        #expect(computer.live?.picture == Data("two".utf8) && computer.live?.text == "Step 2: typed")
        // But never the picture of another app.
        await run("four", .observe, ["app": "com.example.b", "blind": "yes"])
        #expect(computer.live?.picture == nil && computer.live?.step == 0)
    }

    @Test func namesTheAppInThePictureNotTheOneRefused() async {
        await run("one", .observe, ["app": "com.example.a", "answers": "com.example.a"])
        await run("two", .observe, ["app": "com.example.b", "fail": "yes"])
        await run("three", .click, ["answers": "com.example.a"])
        #expect(computer.live?.app.bundleID == "com.example.a" && computer.live?.step == 1)
    }

    enum Ending: CaseIterable { case end, stop, off, disconnected }

    @Test(arguments: Ending.allCases)
    func nothingIsKeptAfterwards(_ ending: Ending) async {
        await run("one", .observe, ["app": "com.example.a"])
        #expect(computer.live != nil)
        switch ending {
        case .end: await run("two", .end)
        case .stop: computer.stop()
        case .off: computer.setOn(false)
        case .disconnected: computer.disconnected()
        }
        #expect(computer.live == nil)
    }

    func live(_ step: Int = 0) -> LiveView { LiveView(chat: "c", app: app, action: .click, step: step) }

    @Test func neverTakesTheKeyboardAndIsInNoPicture() throws {
        let live = LivePanel(stop: {}, screens: { [screen] }, windows: { _ in [] })
        live.show(self.live())
        let panel = try #require(live.panel)
        #expect(!panel.canBecomeKey && !panel.canBecomeMain && panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.sharingType == .none && panel.level == .floating && !panel.hidesOnDeactivate)
        live.show(nil)
        #expect(live.panel == nil && !panel.isVisible)
    }

    /// Wherever the app's window is, a click by position does not reach the panel.
    @Test(arguments: [
        CGRect(x: 900, y: 0, width: 540, height: 500), CGRect(x: 0, y: 0, width: 1440, height: 500),
        CGRect(x: 400, y: 200, width: 600, height: 400), screen, CGRect(x: 100, y: 100, width: 1300, height: 700),
    ])
    func noClickForTheAppLandsOnIt(_ window: CGRect) throws {
        let live = LivePanel(stop: {}, screens: { [screen] }, windows: { _ in [window] })
        live.show(self.live())
        defer { live.show(nil) }
        let panel = try #require(live.panel)
        #expect(panel.ignoresMouseEvents == panel.frame.intersects(window))
        #expect(live.isOverApp == panel.ignoresMouseEvents)
    }

    @Test func movesOnlyWhenTheAppComesUnderIt() throws {
        var window = CGRect(x: 0, y: 0, width: 600, height: 500)
        let live = LivePanel(stop: {}, screens: { [screen] }, windows: { _ in [window] })
        live.show(self.live())
        defer { live.show(nil) }
        let panel = try #require(live.panel)
        // The person moved it.
        let place = CGRect(origin: CGPoint(x: 700, y: 300), size: LivePanel.size)
        panel.setFrame(place, display: false)
        live.show(self.live(1))
        #expect(panel.frame == place)
        window = CGRect(x: 650, y: 250, width: 600, height: 500)
        live.show(self.live(2))
        #expect(!panel.frame.intersects(window) && !panel.ignoresMouseEvents)
    }

    /// The person moves the app's window between two steps.
    @Test func getsOutOfTheWayWithoutANewStep() throws {
        var windows: [CGRect] = []
        let live = LivePanel(stop: {}, screens: { [screen] }, windows: { _ in windows })
        live.show(self.live())
        defer { live.show(nil) }
        let panel = try #require(live.panel)
        windows = [panel.frame]
        live.check()
        #expect(!panel.frame.intersects(windows[0]) && !panel.ignoresMouseEvents)
        windows = [screen]
        live.check()
        #expect(panel.ignoresMouseEvents)
        windows = []
        live.check()
        #expect(!panel.ignoresMouseEvents)
    }

    @Test func looksOnceASecond() async throws {
        var asked = 0
        let live = LivePanel(
            stop: {}, screens: { [screen] },
            windows: { _ in
                asked += 1
                return []
            })
        live.show(self.live())
        #expect(await eventually { asked >= 2 })
        live.show(nil)
    }

    @Test func closesWithoutANewStepAndComesBack() {
        let live = LivePanel(quiet: .zero, stop: {}, screens: { [screen] }, windows: { _ in [] })
        live.show(self.live())
        #expect(live.panel != nil)
        live.check()
        #expect(live.panel == nil)
        live.show(self.live(1))
        #expect(live.panel != nil)
        live.show(nil)
        let patient = LivePanel(stop: {}, screens: { [screen] }, windows: { _ in [] })
        patient.show(self.live())
        patient.check()
        #expect(patient.panel != nil)
        patient.show(nil)
    }

    /// A click, as macOS delivers it.
    @Test func oneClickOnStopStops() async throws {
        var stops = 0
        let live = LivePanel(stop: { stops += 1 }, screens: { [screen] }, windows: { _ in [] })
        live.show(self.live())
        defer { live.show(nil) }
        let panel = try #require(live.panel)
        panel.contentView?.layoutSubtreeIfNeeded()
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(
                with: type, location: CGPoint(x: LivePanel.size.width - 36, y: 24), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)
            panel.sendEvent(try #require(event))
        }
        #expect(await eventually { stops == 1 })
        #expect(!panel.isKeyWindow)
    }

    /// The agent did not get it, so it is not what the agent sees.
    @Test(arguments: [true, false])
    func aLateResultIsNotShown(_ stops: Bool) async {
        let control = LateControl()
        computer.start { _, _ in control }
        computer.receive(request("1", app: "com.example.a"))
        #expect(await eventually { control.isWaiting })
        if stops { computer.stop() } else { computer.cancel("1") }
        control.answer()
        // The next request shows that the late answer was dealt with.
        computer.setOn(true)
        computer.receive(request("2", .listApps))
        #expect(await eventually { control.handled == 2 })
        #expect(computer.live == nil)
    }

    @Test func hiddenUntilTheNextTime() {
        let live = LivePanel(stop: {}, screens: { [screen] }, windows: { _ in [] })
        live.show(self.live())
        live.hide()
        live.show(self.live(1))
        #expect(live.panel == nil)
        live.show(nil)
        live.show(self.live())
        #expect(live.panel != nil)
        live.show(nil)
    }

    @Test func theWindowListCountsFromTheTop() {
        let frame = CGRect(x: 10, y: 20, width: 100, height: 50)
        #expect(LivePanel.flipped(frame, height: 900) == CGRect(x: 10, y: 830, width: 100, height: 50))
    }

    @Test func onUntilSwitchedOff() {
        let store = MemoryDefaults()
        let preferences = Preferences(store: store)
        #expect(preferences.showsLive)
        preferences.showsLive = false
        #expect(!Preferences(store: store).showsLive)
    }
}
