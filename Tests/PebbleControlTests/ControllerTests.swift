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
    var facts = Facts(window: "W", parts: [.init(role: "AXTextField", label: "Note")])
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

    /// Who signed the app, and the process that is looked at.
    var signedBy: String? = team
    var windowOf: String? = team
    func signer(of app: String) async -> String? { signedBy }
    func signer(of target: Target) async -> String? { windowOf }

    func isBrowser(_ bundleID: String) -> Bool { bundleID == "org.browser" }

    var isPebble = false
    func isPebble(_ app: String) async -> Bool { isPebble }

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

    func plan(_ act: Act, on target: Target) async throws -> Plan<String> {
        if stale { throw DeviceError(.stale, "Changed.") }
        if case .type(let text, _) = act { return Plan(steps: TextChunks.split(text), facts: facts) }
        return Plan(steps: ["\(act)"], note: "A note.", facts: facts)
    }

    func send(_ step: String, to target: Target, gate: Gate) async throws {
        try gate { lock.withLock { _events.append(step) } }
        onEvent?(events.count)
    }
}

private func controller(
    _ mac: FakeMac, _ settings: ControlSettings = settings(enabled: true, allowed: [app]), ask: AccessAnswer = .no,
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
        if count == 3 { control.update(settings(allowed: [app])) }
    }
    let look = await control.look()
    #expect(await control.type(String(repeating: "abcd", count: 100), look).code == .failed)
    #expect(mac.events.count == 3)
    #expect(await control.look().code == .off)
}

@Test(arguments: [ErrorCode.off, .blocked, .denied, .locked, .permission])
func whatChangesDuringAnActionEndsIt(_ reason: ErrorCode) async {
    let mac = FakeMac()
    let control = controller(mac)
    mac.onEvent = { count in
        guard count == 2 else { return }
        switch reason {
        case .off: control.update(settings(enabled: false, allowed: [app]))
        case .blocked: control.update(settings(enabled: true, allowed: [app], blocked: [app]))
        case .denied: control.update(settings(enabled: true))
        case .locked: mac.isLocked = true
        default: mac.permissions = Permissions(screen: true, accessibility: false)
        }
    }
    let look = await control.look()
    #expect(await control.type(String(repeating: "abcd", count: 100), look).code == .failed)
    #expect(mac.events.count == 2)
    // The next request gets the real reason.
    #expect(await control.look().code == reason)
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
    let settings = settings(enabled: true)
    #expect(await controller(FakeMac(), settings, ask: .no).look().code == .denied)
    let once = controller(FakeMac(), settings, ask: .once)
    #expect(await once.look().code == nil)
    // "Always" only counts when the app has put it into the settings.
    #expect(await controller(FakeMac(), settings, ask: .always).look().code == .denied)
}

@Test func noQuestionForWhatCanNeverBe() async {
    let mac = FakeMac()
    let control = Controller(desktop: mac, settle: .zero) { _, _ in
        Issue.record("asked")
        return .once
    }
    control.update(settings(enabled: true))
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
    control.update(settings(enabled: true))
    let task = Task { await control.look() }
    for await _ in asked { break }
    control.update(settings())
    answerSignal.yield()
    #expect(await task.value.code == .off)
}

@Test func endForgets() async {
    let mac = FakeMac()
    let control = controller(mac, settings(enabled: true), ask: .once)
    let look = await control.look()
    #expect(await control.handle(request(.end)).code == nil)
    #expect(await control.type("x", look).code == .stale)
}

@Test func whatWasSeenBeforeAStopDoesNotCountAfterIt() async {
    let on = settings(enabled: true, allowed: [app])
    let mac = FakeMac()
    let undone = controller(mac)
    let before = await undone.look()
    undone.update(settings(allowed: [app]))
    undone.update(on)
    #expect(await undone.type("x", before).code == .stale)
    // Also in the middle of a text.
    let control = controller(mac)
    mac.onEvent = { count in
        if count == 2 {
            control.update(settings(allowed: [app]))
            control.update(on)
        }
    }
    let look = await control.look()
    #expect(await control.type(String(repeating: "abcd", count: 100), look).code == .failed)
    #expect(mac.events.count == 2)
}

@Test func anAnswerFromBeforeAStopDoesNotCount() async {
    let (asked, signal) = AsyncStream.makeStream(of: Void.self)
    let (answer, answerSignal) = AsyncStream.makeStream(of: Void.self)
    let questions = Counter()
    let control = Controller(desktop: FakeMac(), settle: .zero) { _, _ in
        questions.up()
        signal.yield()
        for await _ in answer { break }
        return .once
    }
    control.update(settings(enabled: true))
    let task = Task { await control.look() }
    for await _ in asked { break }
    // The connection was lost: the app sends `end` meanwhile.
    _ = await control.handle(request(.end))
    answerSignal.yield()
    #expect(await task.value.code == .stale)
    // Nor later on: the app is asked about again.
    answerSignal.yield()
    #expect(await control.look().code == nil)
    #expect(questions.count == 2)
}

@Test func theAddressOfPebbleBelongsToTheLook() async {
    let old = settings(enabled: true, allowed: [app], pebbleOrigin: "https://old.example")
    let new = settings(enabled: true, allowed: [app], pebbleOrigin: "https://new.example")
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
    mac.onLook = { control.update(settings(allowed: [app])) }
    #expect(await control.look().code == .off)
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
    let on = settings(enabled: true)
    #expect(await controller(mac, settings(allowed: [app])).handle(open()).code == .off)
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
    let stop = settings(enabled: false, allowed: [app])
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
    #expect(await control.handle(open()).code == .failed)
    #expect(mac.events == ["open \(app)"])
    #expect(await control.look().code == .off)
}

/// The window is there, but may not be looked at any more.
@Test func openedButTheAccessIsGone() async {
    let mac = FakeMac()
    let control = controller(mac)
    mac.onLook = { control.update(settings(enabled: true)) }
    guard case .failure(let error) = await control.handle(open()) else {
        Issue.record("No failure")
        return
    }
    #expect(error.code == .failed && error.message.hasPrefix("The app was opened"))
    #expect(mac.events == ["open \(app)"])
}

// MARK: Levels, check and authorize

private let send = Facts(window: "W", parts: [.init(role: "AXButton", label: "Send")])

/// Counts the questions, and answers all the same.
private final class Touch: @unchecked Sendable {
    private let lock = NSLock()
    private var _asked: [SensitiveAction] = []
    let answer: Bool
    var onAsk: (@Sendable () -> Void)?
    init(_ answer: Bool) { self.answer = answer }
    var asked: [SensitiveAction] { lock.withLock { _asked } }
    func ask(_ action: SensitiveAction) -> Bool {
        lock.withLock { _asked.append(action) }
        onAsk?()
        return answer
    }
}

private func controller(_ mac: FakeMac, _ touch: Touch, lasts: Duration = .seconds(60)) -> Controller<FakeMac> {
    let control = Controller(
        desktop: mac, settle: .zero, touch: lasts, authorize: { action, _ in touch.ask(action) }, ask: { _, _ in .no })
    control.update(settings(enabled: true, allowed: [app]))
    return control
}

private func click(_ look: Result<JSONValue, DeviceError>) -> DeviceRequest {
    request(.click, ["capture_id": look.id, "ref": .string("e1")])
}

private func check(
    _ look: Result<JSONValue, DeviceError>, _ level: String = "routine", reason: String? = nil
) -> DeviceRequest {
    var params: [String: JSONValue] = [
        "action": .string("click"), "level": .string(level),
        "params": .object(["capture_id": look.id, "ref": .string("e1")]),
    ]
    if let reason { params["reason"] = .string(reason) }
    return request(.check, params)
}

@Test func sensitiveActionsTakeATouchEveryTime() async {
    let mac = FakeMac()
    mac.facts = send
    let yes = Touch(true)
    let control = controller(mac, yes)
    let first = await control.handle(click(await control.look()))
    #expect(first.code == nil)
    #expect(await control.handle(click(first)).code == nil)
    #expect(mac.events.count == 2)
    let action = SensitiveAction(
        app: AppInfo(bundleID: app, name: "Calculator"), window: "W", summary: "Click “Send”")
    #expect(yes.asked == [action, action])
}

@Test func withoutATouchNothingSensitiveHappens() async {
    let mac = FakeMac()
    mac.facts = send
    let no = controller(mac, Touch(false))
    #expect(await no.handle(click(await no.look())).code == .denied)
    // Also when the app does not know how to ask.
    let old = controller(mac)
    #expect(await old.handle(click(await old.look())).code == .denied)
    #expect(mac.events.isEmpty)
}

@Test func routineActionsAreNotAskedAbout() async {
    let mac = FakeMac()
    let touch = Touch(false)
    let control = controller(mac, touch)
    #expect(await control.type("x", await control.look()).code == nil)
    #expect(touch.asked.isEmpty)
}

@Test func afterTheTouchEverythingIsCheckedAgain() async {
    let mac = FakeMac()
    let touch = Touch(true)
    let control = controller(mac, touch)
    let changes: [(ErrorCode, @Sendable () -> Void)] = [
        (.stale, { mac.facts.parts[0].label = "Send to all" }),
        (.stale, { mac.facts.dialog = true }),
        (.stale, { mac.stale = true }),
        (.locked, { mac.isLocked = true }),
        (.off, { control.update(settings(allowed: [app])) }),
        (.denied, { control.update(settings(enabled: true)) }),
    ]
    for (expected, change) in changes {
        control.update(settings(enabled: true, allowed: [app]))
        (mac.facts, mac.stale, mac.isLocked) = (send, false, false)
        touch.onAsk = nil
        let look = await control.look()
        touch.onAsk = change
        #expect(await control.handle(click(look)).code == expected)
    }
    #expect(touch.asked.count == changes.count)
    #expect(mac.events.isEmpty)
}

@Test func aTouchDoesNotLast() async {
    let mac = FakeMac()
    mac.facts = send
    let control = controller(mac, Touch(true), lasts: .zero)
    #expect(await control.handle(click(await control.look())).code == .denied)
    #expect(mac.events.isEmpty)
}

@Test func checkingDoesNothing() async throws {
    let mac = FakeMac()
    mac.facts = send
    let touch = Touch(true)
    let control = controller(mac, touch)
    let look = await control.look()
    let answer = try await control.handle(check(look)).get()
    #expect(
        answer
            == .object([
                "level": .string("sensitive"), "label": .string("Click “Send”"), "on_its_own": .bool(false),
                "auto": .bool(false),
            ]))
    #expect(mac.events.isEmpty && touch.asked.isEmpty)
    // The capture still works.
    #expect(await control.handle(click(look)).code == nil)
    #expect(await control.handle(check(look)).code == .stale)
}

@Test func theStricterSideWins() async throws {
    let mac = FakeMac()
    let touch = Touch(true)
    let control = controller(mac, touch)
    let look = await control.look()
    #expect(try await control.handle(check(look)).get()["level"]?.string == "routine")
    #expect(try await control.handle(check(look, "sensitive", reason: "Odd")).get()["level"]?.string == "sensitive")
    // A later, milder check does not take it back.
    _ = await control.handle(check(look))
    let next = await control.handle(click(look))
    #expect(next.code == nil)
    #expect(touch.asked.map(\.pebbleReason) == ["Odd"])
    // It was about that look only.
    #expect(await control.handle(click(next)).code == nil)
    #expect(touch.asked.count == 1)
}

@Test func checkingFollowsTheRules() async throws {
    let mac = FakeMac()
    let control = controller(mac)
    let look = await control.look()
    func open(_ id: String) -> DeviceRequest {
        request(
            .check,
            ["action": .string("open"), "level": .string("routine"), "params": .object(["app": .string(id)])])
    }
    let answer = try await control.handle(open(app)).get()
    #expect(answer["label"]?.string == "Open “Calculator”" && answer["level"]?.string == "routine")
    #expect(await control.handle(open("com.apple.Terminal")).code == .blocked)
    #expect(await control.handle(open("org.browser")).code == .blocked)
    #expect(await control.handle(open("made.up")).code == .failed)
    // Only for actions that act, and never for another check.
    for action in ["observe", "check", "calendar_create", "nonsense"] {
        let nested = request(
            .check, ["action": .string(action), "level": .string("routine"), "params": .object(["app": .string(app)])])
        #expect(await control.handle(nested).code != nil, "\(action)")
    }
    #expect(await control.handle(check(look, "harmless")).code == .failed)
    control.update(settings(enabled: true))
    #expect(await control.handle(check(look)).code == .denied)
    control.update(settings(enabled: false))
    #expect(await control.handle(check(look)).code == .off)
    #expect(mac.events.isEmpty)
}

@Test func onItsOwnIsPerChatAndApp() async throws {
    let mac = FakeMac()
    let control = controller(mac)
    let own = OnItsOwn(chat: "a", app: app)
    for (settings, expected) in [
        (settings(enabled: true, allowed: [app], onItsOwn: [own]), true),
        (settings(enabled: true, allowed: [app], onItsOwn: [OnItsOwn(chat: "b", app: app)]), false),
        (settings(enabled: true, allowed: [app], onItsOwn: [OnItsOwn(chat: "a", app: "x.y")]), false),
        (settings(enabled: true, allowed: [app], onItsOwnApps: [app]), true),
        (settings(enabled: true, allowed: [app], onItsOwnApps: ["x.y"]), false),
    ] {
        control.update(settings)
        #expect(try await control.handle(check(await control.look())).get()["on_its_own"] == .bool(expected))
    }
}

@Test func aStopWhileAskingForATouchIsAStop() async {
    let mac = FakeMac()
    mac.facts = send
    let touch = Touch(false)
    let control = controller(mac, touch)
    let look = await control.look()
    touch.onAsk = { control.update(settings(enabled: false, allowed: [app])) }
    #expect(await control.handle(click(look)).code == .off)
}

@Test func checkingALookFromBeforeAStop() async {
    let control = controller(FakeMac())
    let look = await control.look()
    control.update(settings(enabled: false, allowed: [app]))
    control.update(settings(enabled: true, allowed: [app]))
    #expect(await control.handle(check(look)).code == .stale)
}

// MARK: Who signed the app

@Test func anotherAppUnderTheSameIdIsAskedAbout() async {
    let mac = FakeMac()
    let asked = Counter()
    let control = Controller(desktop: mac, settle: .zero) { _, _ in
        asked.up()
        return .once
    }
    control.update(settings(enabled: true, allowed: [app]))
    #expect(await control.look().code == nil && asked.count == 0)
    for (number, other) in ["team:OTHER", nil, "team:THIRD"].enumerated() {
        (mac.signedBy, mac.windowOf) = (other, other)
        #expect(await control.look().code == nil)
        #expect(await control.look().code == nil)
        // Once for each app, though all have the same id.
        #expect(asked.count == number + 1)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func up() { lock.withLock { value += 1 } }
}

@Test func theListDoesNotShowTheSettings() async throws {
    let mac = FakeMac()
    func list(_ settings: ControlSettings) async throws -> JSONValue {
        try await controller(mac, settings).handle(request(.listApps)).get()
    }
    let calculator: JSONValue = .object(["bundle_id": .string(app), "name": .string("Calculator")])
    // Terminal and the browser are never in it.
    for same in [
        settings(enabled: true), settings(enabled: true, allowed: [app]),
        settings(enabled: true, allowed: [app], onItsOwnApps: [app]),
    ] {
        #expect(try await list(same) == .object(["apps": .array([calculator])]))
    }
    #expect(try await list(settings(enabled: true, blocked: ["com.apple.Calculator"])) == .object(["apps": .array([])]))
}

/// Otherwise pebble would take a click that happened for one that did not.
@Test func afterTheActionAFailedLookIsAlwaysFailed() async {
    let mac = FakeMac()
    let control = controller(mac)
    let changes: [(ErrorCode, @Sendable () -> Void)] = [
        (.off, { control.update(settings(allowed: [app])) }),
        (.denied, { control.update(settings(enabled: true)) }),
        (.blocked, { control.update(settings(enabled: true, allowed: [app], blocked: [app])) }),
        (.locked, { mac.isLocked = true }),
        (.permission, { mac.permissions = Permissions(screen: true, accessibility: false) }),
        (.failed, { mac.windowAfter = 1 }),
    ]
    for (i, (code, change)) in changes.enumerated() {
        control.update(settings(enabled: true, allowed: [app]))
        (mac.isLocked, mac.windowAfter) = (false, 0)
        mac.permissions = Permissions(screen: true, accessibility: true)
        let look = await control.look()
        mac.onEvent = { _ in change() }
        guard case .failure(let error) = await control.type("x", look) else {
            Issue.record("No failure for \(code)")
            continue
        }
        #expect(error.code == .failed && error.message.hasPrefix("The action was done"))
        #expect(mac.events.count == i + 1)
        // The next request gets the real reason.
        if code != .failed { #expect(await control.look().code == code) }
    }
}

@Test func theProcessCountsNotOnlyTheFile() async {
    let mac = FakeMac()
    mac.windowOf = "team:OTHER"
    #expect(await controller(mac).look().code == .denied)
}

@Test func aSignerThatChangesInTheSettingsEndsAnAction() async {
    let mac = FakeMac()
    let control = controller(mac)
    mac.onEvent = { count in
        guard count == 2 else { return }
        control.update(ControlSettings(enabled: true, allowed: [app], signers: [app: "team:OTHER"]))
    }
    #expect(await control.type(String(repeating: "abcd", count: 100), await control.look()).code == .failed)
    #expect(mac.events.count == 2)
}

@Test func openingAnotherAppUnderTheSameId() async {
    let mac = FakeMac()
    mac.signedBy = "team:OTHER"
    #expect(await controller(mac).handle(open()).code == .denied)
    #expect(mac.events.isEmpty)
    // It is replaced between the question and the start.
    mac.signedBy = team
    let control = controller(mac)
    mac.beforeOpen = { control.update(ControlSettings(enabled: true, allowed: [app], signers: [app: "team:NEW"])) }
    #expect(await control.handle(open()).code == .denied)
    #expect(mac.events.isEmpty)
}

@Test func theLevelSentWithTheActionCounts() async {
    let mac = FakeMac()
    let touch = Touch(true)
    let control = controller(mac, touch)
    func click(_ look: Result<JSONValue, DeviceError>, _ level: JSONValue?) -> DeviceRequest {
        request(
            .click, ["capture_id": look.id, "ref": .string("e1"), "level": level ?? .null, "reason": .string("Odd")])
    }
    // Without a check before.
    let first = await control.handle(click(await control.look(), .string("sensitive")))
    #expect(first.code == nil)
    #expect(touch.asked.map(\.pebbleReason) == ["Odd"])
    // Routine never lowers what this side says, and changes nothing else.
    let second = await control.handle(click(first, .string("routine")))
    let third = await control.handle(click(second, nil))
    #expect(third.code == nil && touch.asked.count == 1)
    mac.facts = send
    let fourth = await control.handle(click(third, .string("routine")))
    #expect(fourth.code == nil && touch.asked.count == 2)
    // Nor what was said in a check.
    mac.facts.parts[0].label = "Search"
    _ = await control.handle(check(fourth, "sensitive"))
    let fifth = await control.handle(click(fourth, .string("routine")))
    #expect(fifth.code == nil && touch.asked.count == 3)
    // What cannot be understood is not taken as routine.
    #expect(await control.handle(click(fifth, .string("harmless"))).code == .failed)
    #expect(await control.handle(click(fifth, .int(1))).code == .failed)
    #expect(mac.events.count == 5)
}

@Test func openingThatPebbleFindsSensitive() async {
    func open(_ level: String) -> DeviceRequest {
        request(.open, ["app": .string(app), "level": .string(level), "reason": .string("Odd")])
    }
    let mac = FakeMac()
    let no = Touch(false)
    #expect(await controller(mac, no).handle(open("sensitive")).code == .denied)
    #expect(mac.events.isEmpty)
    #expect(
        no.asked == [
            SensitiveAction(
                app: AppInfo(bundleID: app, name: "Calculator"), window: "", summary: "Open “Calculator”",
                pebbleReason: "Odd")
        ])
    #expect(await controller(mac, Touch(true), lasts: .zero).handle(open("sensitive")).code == .denied)
    #expect(mac.events.isEmpty)
    #expect(await controller(mac, Touch(true)).handle(open("sensitive")).code == nil)
    #expect(await controller(mac, no).handle(open("routine")).code == nil)
    #expect(no.asked.count == 1 && mac.events.count == 2)
}

@Test func afterANoNobodyIsAskedForAWhile() async {
    let mac = FakeMac()
    let touch = Touch(false)
    let control = controller(mac, touch)
    mac.facts = send
    #expect(await control.handle(click(await control.look())).code == .denied)
    #expect(await control.handle(click(await control.look())).code == .denied)
    #expect(touch.asked.count == 1)
    // Neither ending the chat nor another chat helps.
    _ = await control.handle(request(.end))
    #expect(await control.handle(click(await control.look())).code == .denied)
    #expect(touch.asked.count == 1)
    let other = await control.look(chat: "b")
    let act = request(.click, ["capture_id": other.id, "ref": .string("e1")], chat: "b")
    #expect(await control.handle(act).code == .denied)
    #expect(touch.asked.count == 1)
    // Routine steps go on.
    mac.facts.parts[0].label = "Search"
    #expect(await control.handle(click(await control.look())).code == nil)
}

@Test func noAnswerCountsAsANo() async {
    let mac = FakeMac()
    mac.facts = send
    let touch = Touch(false)
    let control = controller(mac, touch)
    // The time runs out while the question is open.
    let look = await control.look()
    touch.onAsk = { mac.isLocked = true }
    #expect(await control.handle(click(look)).code == .locked)
    mac.isLocked = false
    #expect(await control.handle(click(await control.look())).code == .denied)
    #expect(touch.asked.count == 1)
}

@Test func anAppReplacedWhileAskingForATouch() async {
    let mac = FakeMac()
    let touch = Touch(true)
    let control = controller(mac, touch)
    touch.onAsk = { mac.signedBy = "team:OTHER" }
    let act = request(.open, ["app": .string(app), "level": .string("sensitive")])
    #expect(await control.handle(act).code == .denied)
    #expect(touch.asked.count == 1 && mac.events.isEmpty)
}

@Test func whatMayRunInAuto() async throws {
    let mac = FakeMac()
    let control = controller(mac, Touch(true))
    func auto(_ capture: JSONValue?, _ level: String = "routine") async throws -> JSONValue? {
        let params: [String: JSONValue] = ["capture_id": capture ?? .null, "ref": .string("e1")]
        let check: [String: JSONValue] = [
            "action": .string("click"), "level": .string(level), "params": .object(params),
        ]
        return try await control.handle(request(.check, check)).get()["auto"]
    }
    mac.facts = Facts(parts: [.init(role: "AXButton", label: "Search")])
    #expect(try await auto(control.look().id) == .bool(true))
    mac.facts.parts[0].role = "AXPopUpButton"
    #expect(try await auto(control.look().id) == .bool(false))
    // Never what pebble calls sensitive, and not once it has said so.
    mac.facts.parts[0].role = "AXButton"
    let id = await control.look().id
    #expect(try await auto(id, "sensitive") == .bool(false))
    #expect(try await auto(id) == .bool(false))
}

/// Opening is `auto` only for what the person put on the list.
@Test func openingInAuto() async throws {
    let mac = FakeMac()
    func auto(_ settings: ControlSettings, _ level: String = "routine") async throws -> JSONValue? {
        // "Once" for this chat, if it is asked.
        let control = controller(mac, settings, ask: .once)
        _ = await control.look()
        let check: [String: JSONValue] = [
            "action": .string("open"), "level": .string(level), "params": .object(["app": .string(app)]),
        ]
        return try await control.handle(request(.check, check)).get()["auto"]
    }
    let allowed = settings(enabled: true, allowed: [app])
    #expect(try await auto(allowed) == .bool(true))
    #expect(try await auto(settings(enabled: true, allowed: [app], onItsOwnApps: [app])) == .bool(true))
    #expect(try await auto(allowed, "sensitive") == .bool(false))
    #expect(try await auto(settings(enabled: true)) == .bool(false))
    #expect(try await auto(settings(enabled: true, allowed: ["x.y"])) == .bool(false))
    // Another app under the same id, or one without a signer.
    for other in ["team:OTHER", nil] {
        (mac.signedBy, mac.windowOf) = (other, other)
        #expect(try await auto(allowed) == .bool(false))
    }
}

/// What pebble runs only because `check` said `auto` does nothing once that is over.
@Test func autoThatIsOver() async throws {
    let mac = FakeMac()
    let touch = Touch(true)
    let control = controller(mac, touch)
    func click(_ capture: JSONValue?, auto: JSONValue = .bool(true), level: String = "routine") -> DeviceRequest {
        request(
            .click,
            ["capture_id": capture ?? .null, "ref": .string("e1"), "level": .string(level), "auto": auto])
    }
    mac.facts = Facts(parts: [.init(role: "AXButton", label: "Search")])
    #expect(await control.handle(click(control.look().id)).code == nil)
    #expect(mac.events.count == 1)
    // Routine or sensitive by now: nothing is done, and nobody is asked.
    for part in [Facts.Part(role: "AXPopUpButton", label: "Kind"), .init(role: "AXButton", label: "Send")] {
        mac.facts.parts = [part]
        let look = await control.look()
        #expect(await control.handle(click(look.id)).code == .stale)
        #expect(mac.events.count == 1 && touch.asked.isEmpty)
        // It can be checked again, and run with a yes.
        #expect(try await control.handle(check(look)).get()["auto"] == .bool(false))
    }
    let look = await control.look()
    #expect(await control.handle(click(look.id)).code == .stale)
    #expect(await control.handle(click(look.id, auto: .bool(false))).code == nil)
    #expect(mac.events.count == 2 && touch.asked.count == 1)
    // Used up now, as always.
    #expect(await control.handle(check(look)).code == .stale)
    // What pebble itself calls sensitive never runs for this reason.
    mac.facts.parts = [.init(role: "AXButton", label: "Search")]
    let next = await control.look()
    #expect(await control.handle(click(next.id, level: "sensitive")).code == .stale)
    #expect(await control.handle(click(next.id)).code == .stale)
    #expect(await control.handle(click(control.look().id, auto: .string("yes"))).code == .failed)
    #expect(mac.events.count == 2 && touch.asked.count == 1)
}

@Test func openingInAutoThatIsOver() async throws {
    let mac = FakeMac()
    let asked = Counter()
    func open(_ settings: ControlSettings, _ id: String = app, level: String = "routine") async -> ErrorCode? {
        let control = Controller(desktop: mac, settle: .zero) { _, _ in
            asked.up()
            return .once
        }
        control.update(settings)
        return await control.handle(
            request(.open, ["app": .string(id), "level": .string(level), "auto": .bool(true)])
        ).code
    }
    let allowed = settings(enabled: true, allowed: [app])
    // Taken off the list, called sensitive, or another app by now.
    #expect(await open(settings(enabled: true)) == .stale)
    #expect(await open(allowed, level: "sensitive") == .stale)
    #expect(await open(allowed, "com.apple.Terminal") == .blocked)
    #expect(await open(allowed, "org.browser") == .blocked)
    #expect(mac.events.isEmpty && asked.count == 0)
    #expect(await open(allowed) == nil)
    #expect(mac.events == ["open \(app)"] && asked.count == 0)
    (mac.signedBy, mac.windowOf) = ("team:OTHER", "team:OTHER")
    #expect(await open(allowed) == .stale)
    #expect(mac.events.count == 1 && asked.count == 0)
}

/// Pebble under another name: nobody is asked about it, and being on the list
/// of allowed apps does not help.
@Test func pebbleUnderAnotherNameIsNeverAsked() async {
    let mac = FakeMac()
    mac.isPebble = true
    let asked = Asked()
    for allowed: Set<String> in [[], [app]] {
        let control = Controller(desktop: mac, settle: .zero, start: .seconds(1)) { _, _ in
            asked.count += 1
            return .always
        }
        control.update(settings(enabled: true, allowed: allowed))
        for action in [Action.open, .observe] {
            #expect(await control.handle(request(action, ["app": .string(app)])).code == .blocked)
        }
        let check: [String: JSONValue] = [
            "action": .string("open"), "params": .object(["app": .string(app)]), "level": .string("routine"),
        ]
        #expect(await control.handle(request(.check, check)).code == .blocked)
    }
    #expect(asked.count == 0 && mac.events.isEmpty)
}

private final class Asked: @unchecked Sendable { var count = 0 }
