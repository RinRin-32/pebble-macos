import Foundation
import PebbleProtocol
import Testing

@testable import PebbleControl

private let app = "com.apple.calculator"

/// A Mac that writes down the events it would send.
private final class FakeMac: Desktop, @unchecked Sendable {
    struct Target: Sendable {}
    private let lock = NSLock()
    private var _events: [String] = []
    private var _locked = false
    private var _permissions = Permissions(screen: true, accessibility: true)
    var onEvent: (@Sendable (Int) -> Void)?
    var stale = false
    var onLook: (@Sendable () -> Void)?
    var pebble: String?
    /// How many looks fail before the window is there.
    var windowAfter = 0
    var beforeOpen: (@Sendable () -> Void)?

    var events: [String] { lock.withLock { _events } }
    var isLocked: Bool {
        get { lock.withLock { _locked } }
        set { lock.withLock { _locked = newValue } }
    }
    var permissions: Permissions {
        get { lock.withLock { _permissions } }
        set { lock.withLock { _permissions = newValue } }
    }

    func isBrowser(_ bundleID: String) -> Bool { bundleID == "org.browser" }

    func apps() async -> [InstalledApp] {
        [
            InstalledApp(AppInfo(bundleID: app, name: "Calculator"), running: true),
            InstalledApp(AppInfo(bundleID: "com.apple.Terminal", name: "Terminal"), running: false),
            InstalledApp(AppInfo(bundleID: "org.browser", name: "Browser"), running: false),
        ]
    }

    func open(_ app: String, gate: Gate) async throws {
        beforeOpen?()
        try gate { lock.withLock { _events.append("open \(app)") } }
    }

    func look(at app: String, screenshot: Bool, pebble: String?) async throws -> (View, Target) {
        self.pebble = pebble
        onLook?()
        if windowAfter > 0 {
            windowAfter -= 1
            throw DeviceError(.failed, "No window.")
        }
        let elements = [Element(ref: "e1", role: "button", name: "7", x: 1, y: 2, w: 3, h: 4)]
        let jpeg = screenshot ? Data([1, 2, 3]) : nil
        return (View(window: "W", width: 10, height: 20, elements: elements, jpeg: jpeg), Target())
    }

    func plan(_ act: Act, on target: Target) async throws -> (steps: [String], note: String?) {
        if stale { throw DeviceError(.stale, "Changed.") }
        if case .type(let text, _) = act { return (TextChunks.split(text), nil) }
        return (["\(act)"], "A note.")
    }

    func send(_ step: String, to target: Target, gate: Gate) async throws {
        try gate { lock.withLock { _events.append(step) } }
        onEvent?(events.count)
    }
}

private func controller(
    _ mac: FakeMac, _ settings: ControlSettings = .init(enabled: true, allowed: [app]), ask: AccessAnswer = .no,
    start: Duration = .seconds(10)
) -> Controller<FakeMac> {
    let control = Controller(desktop: mac, settle: .zero, start: start) { _, _ in ask }
    control.update(settings)
    return control
}

private func request(
    _ action: Action, _ params: [String: JSONValue] = [:], chat: String = "a", within: Duration = .seconds(20)
) -> DeviceRequest {
    DeviceRequest(
        id: UUID().uuidString, session: ChatSession(id: chat, title: "Chat"), action: action,
        params: .object(params), deadline: .now + within)
}

extension Controller {
    fileprivate func look(chat: String = "a", screenshot: Bool = false) async -> Result<JSONValue, DeviceError> {
        await handle(request(.observe, ["app": .string(app), "screenshot": .bool(screenshot)], chat: chat))
    }

    fileprivate func type(_ text: String, _ look: Result<JSONValue, DeviceError>, chat: String = "a")
        async -> Result<JSONValue, DeviceError>
    {
        await handle(request(.type, ["capture_id": look.id, "text": .string(text)], chat: chat))
    }
}

extension Result where Success == JSONValue, Failure == DeviceError {
    fileprivate var id: JSONValue { (try? get())?["capture_id"] ?? .null }
    fileprivate var code: ErrorCode? { if case .failure(let error) = self { error.code } else { nil } }
}

@Test func lookingAndActing() async throws {
    let mac = FakeMac()
    let control = controller(mac)
    let look = await control.look(screenshot: true)
    let data = try look.get()
    #expect(data["screenshot"]?.string == "AQID")
    #expect(data["window"]?.string == "W")
    guard case .array(let elements)? = data["elements"] else { return #expect(Bool(false)) }
    #expect(elements[0]["ref"]?.string == "e1")
    let next = await control.type("hello", look)
    #expect(mac.events == ["hello"])
    // The answer to an action is a new look, with a picture if the last had one.
    #expect(try next.get()["screenshot"]?.string == "AQID")
    #expect(next.id != look.id)
    // Unless the action says otherwise.
    let plain = await control.handle(
        request(.key, ["capture_id": next.id, "keys": .string("a"), "screenshot": .bool(false)]))
    #expect(try plain.get()["screenshot"] == nil)
    #expect(try plain.get()["note"]?.string == "A note.")
    #expect(try next.get()["note"] == nil)
}

@Test func aCaptureWorksOnce() async {
    let mac = FakeMac()
    let control = controller(mac)
    let look = await control.look()
    #expect(await control.type("x", look, chat: "b").code == .stale)
    #expect(await control.type("x", look).code == nil)
    #expect(await control.type("x", look).code == .stale)
    // Also when the action failed.
    let second = await control.look()
    mac.stale = true
    #expect(await control.type("x", second).code == .stale)
    mac.stale = false
    #expect(await control.type("x", second).code == .stale)
    #expect(mac.events == ["x"])
}

@Test func stopInTheMiddleOfALongText() async {
    let mac = FakeMac()
    let control = controller(mac)
    mac.onEvent = { count in
        if count == 3 { control.update(.init(enabled: true, allowed: [app], stoppedChats: ["a"])) }
    }
    let look = await control.look()
    #expect(await control.type(String(repeating: "abcd", count: 100), look).code == .stopped)
    #expect(mac.events.count == 3)
    #expect(await control.look().code == .stopped)
    #expect(await control.look(chat: "b").code == nil)
}

@Test(arguments: [ErrorCode.off, .blocked, .denied, .locked, .permission])
func whatChangesDuringAnActionEndsIt(_ reason: ErrorCode) async {
    let mac = FakeMac()
    let control = controller(mac)
    mac.onEvent = { count in
        guard count == 2 else { return }
        switch reason {
        case .off: control.update(.init(enabled: false, allowed: [app]))
        case .blocked: control.update(.init(enabled: true, allowed: [app], blocked: [app]))
        case .denied: control.update(.init(enabled: true))
        case .locked: mac.isLocked = true
        default: mac.permissions = Permissions(screen: true, accessibility: false)
        }
    }
    let look = await control.look()
    #expect(await control.type(String(repeating: "abcd", count: 100), look).code == reason)
    #expect(mac.events.count == 2)
}

@Test func timeoutAndCancelEndAnAction() async {
    let mac = FakeMac()
    let control = controller(mac)
    var look = await control.look()
    let late = request(.type, ["capture_id": look.id, "text": .string("x")], within: .zero)
    #expect(await control.handle(late).code == .timeout)

    look = await control.look()
    let id = look.id
    let (started, signal) = AsyncStream.makeStream(of: Void.self)
    let (go, goSignal) = (DispatchSemaphore(value: 0), signal)
    mac.onEvent = { count in
        if count == 1 {
            goSignal.yield()
            go.wait()
        }
    }
    let task = Task {
        await control.handle(request(.type, ["capture_id": id, "text": .string(String(repeating: "a", count: 200))]))
    }
    for await _ in started { break }
    // One at a time: a second request is refused, not mixed in.
    #expect(await control.look(chat: "b").code == .failed)
    task.cancel()
    go.signal()
    #expect(await task.value.code == .failed)
    #expect(mac.events.count == 1)
}

@Test func asking() async throws {
    let settings = ControlSettings(enabled: true)
    #expect(await controller(FakeMac(), settings, ask: .no).look().code == .denied)
    let once = controller(FakeMac(), settings, ask: .once)
    #expect(await once.look().code == nil)
    let apps = try await once.handle(request(.listApps)).get()["apps"]
    guard case .array(let list)? = apps else { return #expect(Bool(false)) }
    #expect(list.map { $0["access"]?.string } == ["allowed", "blocked", "blocked"])
    // "Always" only counts when the app has put it into the settings.
    #expect(await controller(FakeMac(), settings, ask: .always).look().code == .denied)
}

@Test func noQuestionForWhatCanNeverBe() async {
    let mac = FakeMac()
    let control = Controller(desktop: mac, settle: .zero) { _, _ in
        Issue.record("asked")
        return .once
    }
    control.update(.init(enabled: true))
    #expect(await control.handle(request(.observe, ["app": .string("com.apple.Terminal")])).code == .blocked)
    #expect(await control.handle(request(.observe, ["app": .string("org.browser")])).code == .blocked)
    #expect(await control.handle(request(.observe, ["app": .string("made.up")])).code == .failed)
    mac.permissions = Permissions(screen: false, accessibility: false)
    #expect(await control.look().code == .permission)
}

@Test func stopWhileAskingBeatsTheAnswer() async {
    let mac = FakeMac()
    let (asked, signal) = AsyncStream.makeStream(of: Void.self)
    let (answer, answerSignal) = AsyncStream.makeStream(of: Void.self)
    let control = Controller(desktop: mac, settle: .zero) { _, _ in
        signal.yield()
        for await _ in answer { break }
        return .once
    }
    control.update(.init(enabled: true))
    let task = Task { await control.look() }
    for await _ in asked { break }
    control.update(.init(enabled: true, stoppedChats: ["a"]))
    answerSignal.yield()
    #expect(await task.value.code == .stopped)
}

@Test func endForgets() async {
    let mac = FakeMac()
    let control = controller(mac, .init(enabled: true), ask: .once)
    let look = await control.look()
    #expect(await control.handle(request(.end)).code == nil)
    #expect(await control.type("x", look).code == .stale)
}

@Test func whatWasSeenBeforeAStopDoesNotCountAfterIt() async {
    let on = ControlSettings(enabled: true, allowed: [app])
    let mac = FakeMac()
    for interruption in [ControlSettings(enabled: true, allowed: [app], stoppedChats: ["a"]), .init(allowed: [app])] {
        let control = controller(mac)
        let look = await control.look()
        control.update(interruption)
        control.update(on)
        #expect(await control.type("x", look).code == .stale)
    }
    // Also in the middle of a text.
    let control = controller(mac)
    mac.onEvent = { count in
        if count == 2 {
            control.update(.init(enabled: true, allowed: [app], stoppedChats: ["a"]))
            control.update(on)
        }
    }
    let look = await control.look()
    #expect(await control.type(String(repeating: "abcd", count: 100), look).code == .stale)
    #expect(mac.events.count == 2)
}

@Test func anAnswerFromBeforeAStopDoesNotCount() async {
    let (asked, signal) = AsyncStream.makeStream(of: Void.self)
    let (answer, answerSignal) = AsyncStream.makeStream(of: Void.self)
    let control = Controller(desktop: FakeMac(), settle: .zero) { _, _ in
        signal.yield()
        for await _ in answer { break }
        return .once
    }
    control.update(.init(enabled: true))
    let task = Task { await control.look() }
    for await _ in asked { break }
    // The connection was lost: the app sends `end` meanwhile.
    _ = await control.handle(request(.end))
    answerSignal.yield()
    #expect(await task.value.code == .stale)
    // Nor later on: the app is still to be asked about.
    guard case .success(let data) = await control.handle(request(.listApps)), case .array(let apps)? = data["apps"]
    else { return #expect(Bool(false)) }
    #expect(apps[0]["access"]?.string == "ask")
}

@Test func theAddressOfPebbleBelongsToTheLook() async {
    let old = ControlSettings(enabled: true, allowed: [app], pebbleOrigin: "https://old.example")
    let new = ControlSettings(enabled: true, allowed: [app], pebbleOrigin: "https://new.example")
    let mac = FakeMac()
    let control = controller(mac, old)
    let look = await control.look()
    #expect(mac.pebble == "https://old.example")
    control.update(new)
    #expect(await control.type("x", look).code == .stale)
    mac.onLook = { control.update(old) }
    #expect(await control.look().code == .stale)
    #expect(mac.events.isEmpty)
}

@Test func nothingSeenLeavesTheMacAfterAStop() async {
    let mac = FakeMac()
    let control = controller(mac)
    mac.onLook = { control.update(.init(enabled: true, allowed: [app], stoppedChats: ["a"])) }
    #expect(await control.look().code == .stopped)
}

@Test func aPictureNeedsScreenRecording() async {
    let mac = FakeMac()
    mac.permissions = Permissions(screen: false, accessibility: true)
    let control = controller(mac)
    #expect(await control.look(screenshot: true).code == .permission)
    #expect(await control.look().code == nil)
}

@Test func aLockedScreen() async {
    let mac = FakeMac()
    mac.isLocked = true
    #expect(await controller(mac).look().code == .locked)
    #expect(await controller(mac).handle(request(.listApps)).code == .locked)
}

private func open(_ id: String = app, screenshot: Bool = false) -> DeviceRequest {
    request(.open, ["app": .string(id), "screenshot": .bool(screenshot)])
}

@Test func openingWaitsForTheWindow() async throws {
    let mac = FakeMac()
    mac.windowAfter = 3
    let control = controller(mac)
    let look = await control.handle(open(screenshot: true))
    #expect(try look.get()["screenshot"]?.string == "AQID")
    #expect(await control.type("x", look).code == nil)
    #expect(mac.events == ["open \(app)", "x"])
}

@Test func anAppWithoutAWindow() async {
    let mac = FakeMac()
    mac.windowAfter = .max
    #expect(await controller(mac, start: .zero).handle(open()).code == .failed)
}

@Test func openingFollowsTheRulesOfTheApp() async {
    let mac = FakeMac()
    let on = ControlSettings(enabled: true)
    #expect(await controller(mac, .init(allowed: [app])).handle(open()).code == .off)
    #expect(await controller(mac, on, ask: .no).handle(open()).code == .denied)
    #expect(await controller(mac, on, ask: .once).handle(open("com.apple.Terminal")).code == .blocked)
    #expect(await controller(mac, on, ask: .once).handle(open("org.browser")).code == .blocked)
    #expect(await controller(mac, on, ask: .once).handle(open("made.up")).code == .failed)
    mac.permissions = Permissions(screen: false, accessibility: true)
    #expect(await controller(mac).handle(open(screenshot: true)).code == .permission)
    #expect(mac.events.isEmpty)
    #expect(await controller(mac, on, ask: .once).handle(open()).code == nil)
    #expect(mac.events == ["open \(app)"])
}

@Test func aStopBeforeOrAfterOpening() async {
    let stop = ControlSettings(enabled: false, allowed: [app])
    let mac = FakeMac()
    var control = controller(mac)
    mac.beforeOpen = { [control] in control.update(stop) }
    #expect(await control.handle(open()).code == .off)
    #expect(mac.events.isEmpty)
    // While waiting for the window.
    mac.beforeOpen = nil
    mac.windowAfter = .max
    control = controller(mac)
    mac.onLook = { [control] in control.update(stop) }
    #expect(await control.handle(open()).code == .off)
}
