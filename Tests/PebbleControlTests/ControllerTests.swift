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

    var events: [String] { lock.withLock { _events } }
    var isLocked: Bool {
        get { lock.withLock { _locked } }
        set { lock.withLock { _locked = newValue } }
    }
    var permissions: Permissions {
        get { lock.withLock { _permissions } }
        set { lock.withLock { _permissions = newValue } }
    }

    func apps() async -> [InstalledApp] {
        [
            InstalledApp(AppInfo(bundleID: app, name: "Calculator"), running: true),
            InstalledApp(AppInfo(bundleID: "com.apple.Terminal", name: "Terminal"), running: false),
        ]
    }

    func look(at app: String, screenshot: Bool, pebble: String?) async throws -> (View, Target) {
        let elements = [Element(ref: "e1", role: "button", name: "7", x: 1, y: 2, w: 3, h: 4)]
        let jpeg = screenshot ? Data([1, 2, 3]) : nil
        return (View(window: "W", width: 10, height: 20, elements: elements, jpeg: jpeg), Target())
    }

    func plan(_ act: Act, on target: Target) async throws -> [String] {
        if stale { throw DeviceError(.stale, "Changed.") }
        if case .type(let text, _) = act { return TextChunks.split(text) }
        return ["\(act)"]
    }

    func send(_ step: String, to target: Target, gate: Gate) async throws {
        try gate { lock.withLock { _events.append(step) } }
        onEvent?(events.count)
    }
}

private func controller(
    _ mac: FakeMac, _ settings: ControlSettings = .init(enabled: true, allowed: [app]), ask: AccessAnswer = .no
) -> Controller<FakeMac> {
    let control = Controller(desktop: mac, settle: .zero) { _, _ in ask }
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
    #expect(list.map { $0["access"]?.string } == ["allowed", "blocked"])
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
