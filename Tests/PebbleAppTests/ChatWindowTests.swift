import AppKit
import PebbleProtocol
import SwiftUI
import Testing

@testable import PebbleApp
@testable import PebbleKit

/// A window that is never on the screen. The test says whether it can be seen.
@MainActor private final class StageWindow: NSWindow {
    var isSeen = false {
        didSet { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self) }
    }
    override var occlusionState: NSWindow.OcclusionState { isSeen ? .visible : [] }

    init(width: CGFloat = 900, height: CGFloat = 700) {
        super.init(
            contentRect: NSRect(x: -9000, y: -9000, width: width, height: height), styleMask: [.titled],
            backing: .buffered, defer: false)
        isReleasedWhenClosed = false
    }

    /// An event like those macOS hands to a window. 0 is the hardware.
    func event(
        _ type: NSEvent.EventType = .leftMouseUp, at place: NSPoint = .zero, time: TimeInterval? = nil,
        process: Int64 = 0, user: Int64 = 0, isRepeat: Bool = false
    ) -> NSEvent {
        let time = time ?? ProcessInfo.processInfo.systemUptime
        let made =
            [.keyDown, .keyUp].contains(type)
            ? NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: time, windowNumber: windowNumber,
                context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: isRepeat, keyCode: 49)
            : NSEvent.mouseEvent(
                with: type, location: place, modifierFlags: [], timestamp: time, windowNumber: windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
        let event = made!.cgEvent!.copy()!
        event.setIntegerValueField(.eventSourceUnixProcessID, value: process)
        event.setIntegerValueField(.eventSourceUserID, value: user)
        return NSEvent(cgEvent: event)!
    }

    func click(_ place: NSPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = event(type, at: place)
            PebbleApplication.handle(event) { sendEvent(event) }
        }
    }

    func views<V: NSView>(_ type: V.Type) -> [V] {
        func all(_ view: NSView) -> [V] { ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap(all) }
        return contentView.map(all) ?? []
    }
}

@MainActor private func until(_ isTrue: () async -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(30)
    while !(await isTrue()) {
        try #require(.now < end, "It did not happen.")
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// The second wall: a click made by a program does not approve.
@MainActor @Suite(.serialized) struct PersonPressTests {
    private let window = StageWindow()
    private let button = NSView(frame: NSRect(x: 100, y: 100, width: 80, height: 30))
    private let onButton = NSPoint(x: 120, y: 110)

    init() { window.contentView?.addSubview(button) }

    private func press(_ event: NSEvent?, voiceOver: Bool = false, after: TimeInterval = 0.1) -> Press {
        func look() -> Press {
            .now(on: button, isVoiceOverOn: voiceOver, time: (event?.timestamp ?? 0) + after)
        }
        guard let event else { return look() }
        var press = Press(source: .software)
        PebbleApplication.handle(event) { press = look() }
        return press
    }

    @Test func mouseAndKeyOfAPerson() {
        #expect(press(window.event(at: onButton, time: 1001)) == Press(source: .person))
        #expect(press(window.event(.keyDown, time: 1002)) == Press(source: .person))
        #expect(
            press(window.event(.keyDown, time: 1003, isRepeat: true)) == Press(source: .person, isHeld: true))
    }

    @Test func whatAProgramSent() {
        #expect(press(window.event(at: onButton, time: 1011, process: 4711, user: 501)).source == .software)
        #expect(press(window.event(at: onButton, time: 1012, user: 501)).source == .software)
        #expect(press(window.event(.keyDown, time: 1013, process: 4711), voiceOver: true).source == .software)
    }

    /// The real click before must not speak for a press that came without one.
    @Test func anEventCountsOnceAndOnlyWhileItIsHandled() {
        let click = window.event(at: onButton, time: 1021)
        #expect(press(click).source == .person && press(click).source == .software)
        #expect(press(window.event(at: onButton, time: 1022), after: 1.5).source == .software)
        #expect(press(window.event(.mouseMoved, at: onButton, time: 1023)).source == .software)
        // A program presses right after a click that did something else.
        let other = window.event(at: onButton, time: 1024)
        PebbleApplication.handle(other) {}
        #expect(Press.now(on: button, isVoiceOverOn: false, time: 1024.1).source == .software)
        // The click opened something that waits, and that got a click of its own.
        PebbleApplication.handle(window.event(at: onButton, time: 1025)) {
            PebbleApplication.handle(window.event(time: 1025.1)) {}
            #expect(Press.now(on: button, isVoiceOverOn: false, time: 1025.2).source == .software)
        }
    }

    @Test func aClickBesideTheButtonIsNotOne() {
        #expect(press(window.event(at: NSPoint(x: 120, y: 90), time: 1031)).source == .software)
        #expect(press(StageWindow().event(at: onButton, time: 1032)).source == .software)
        button.removeFromSuperview()
        #expect(press(window.event(at: onButton, time: 1033)).source == .software)
    }

    @Test func withoutAnEventOnlyVoiceOver() {
        #expect(press(nil).source == .software)
        #expect(press(nil, voiceOver: true).source == .assistant)
    }
}

/// The real views in a window outside the screen.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ChatWindowTests {
    private func open(_ web: ChatPebble, width: CGFloat = 900) async throws -> (Chats, LiveChat, StageWindow) {
        let chats = Chats(
            client: PebbleClient(
                address: PebbleAddress("https://pebble.example")!, store: Logins("sam"), transport: web))
        await chats.readLogin()
        chats.draft.text = "Hello"
        let window = StageWindow(width: width)
        let content = NSHostingController(rootView: ChatsView(chats: chats, webPage: { NSView() }, openSettings: {}))
        content.sizingOptions = []
        window.contentViewController = content
        window.setContentSize(NSSize(width: width, height: 700))
        window.orderBack(nil)
        await chats.send()
        let live = try #require(chats.live)
        try await until { await web.events != nil && live.chat.hasLoaded }
        return (chats, live, window)
    }

    private func ask(_ web: ChatPebble, _ text: String = "ls") async {
        let text = String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)
        await web.say(
            #"{"type":"approve_request","cycle_id":"c1","judge_pending":true,"items":[{"call_id":"t1","header":"bash","preview":\#(text),"func_name":"bash","approval_label":"bash","needs_approval":true}]}"#
        )
    }

    /// Where the chat ends up when a warning takes more than one line.
    @Test(arguments: [680, 1000, 1500] as [CGFloat])
    func longWarningsLeaveEverythingInTheWindow(_ width: CGFloat) async throws {
        let web = ChatPebble(["approval-mode": (500, "{}")])
        let (chats, live, window) = try await open(web, width: width)
        try await until { live.mode?.kind == .unknown }
        func box() -> NSRect? {
            window.views(NSTextField.self).first { $0.placeholderString == "Reply" }
                .map { $0.convert($0.bounds, to: nil) }
        }
        try await until { box() != nil }
        let before = box()!
        chats.draft.problem = Words.problem(PebbleError.cancelled)
        // The warning is above the buttons of the box, so the text moves up.
        try await until { box() != before }
        for _ in 0..<5 {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
        }
        let inside = NSRect(x: 0, y: 0, width: width, height: 700)
        #expect(inside.contains(before) && inside.contains(box()!), "\(before) \(box()!)")
    }

    /// The judge's word makes the card longer. Its corner stays, the buttons move.
    @Test func aCardThatGrowsTakesTimeToReadAgain() async throws {
        let web = ChatPebble()
        let (_, live, window) = try await open(web)
        window.isSeen = true
        await ask(web)
        try await until { live.cards.first?.shown == [0] }
        let before = try #require(live.cards.first?.shownAt)
        await web.say(
            #"{"type":"intent_verdict","call_id":"t1","risk_level":"low","recommendation":"approve","intent_summary":"Lists what is there."}"#
        )
        try await until { live.cards.first?.card.items[0].verdict != nil }
        try await until { live.cards.first!.shownAt! > before }
    }

    /// Nobody reads behind a closed window.
    @Test func aCardCountsOnlyInAWindowThatCanBeSeen() async throws {
        let web = ChatPebble()
        let (_, live, window) = try await open(web)
        await ask(web)
        try await until { live.cards.first?.shownAt != nil }
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(live.cards.first?.obstacle(to: .once, by: "sam") == .notAllShown)
        let opened = ProcessInfo.processInfo.systemUptime
        window.isSeen = true
        try await until { live.cards.first?.shown == [0] }
        #expect(live.cards.first!.shownAt! >= opened)
        window.isSeen = false
        #expect(live.cards.first?.shownAt == nil && live.cards.first?.shown == [])
        window.isSeen = true
        #expect(live.cards.first?.shownAt != nil && live.cards.first?.shown == [])
        try await until { live.cards.first?.shown == [0] }
        let front = ProcessInfo.processInfo.systemUptime
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        #expect(live.cards.first!.shownAt! >= front)
        let active = ProcessInfo.processInfo.systemUptime
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        #expect(live.cards.first!.shownAt! >= active)
    }

    /// The whole way of a click, from the window to pebble. Not if somebody else has
    /// logged in, and the window does not know it yet.
    @Test(arguments: [true, false]) func aClickOnApproveApproves(_ isSamePerson: Bool) async throws {
        let web = ChatPebble(["approve": (200, #"{"status":"ok","cycle_id":"c1"}"#)])
        let (chats, live, window) = try await open(web)
        window.isSeen = true
        await ask(web)
        try await until { live.cards.first?.shown == [0] }
        func spots() -> [NSRect] {
            window.views(PersonButton.SpotView.self).map { $0.convert($0.bounds, to: nil) }
        }
        try await until { spots().count == 2 }
        // "Deny" and "Approve", from left to right.
        let approve = spots().max { $0.minX < $1.minX }!
        try await until { ProcessInfo.processInfo.systemUptime - live.cards.first!.shownAt! > OpenCard.readingTime }
        if !isSamePerson { try await chats.client.signIn(username: "kim", password: "made up") }
        window.click(NSPoint(x: approve.midX, y: approve.midY))
        if isSamePerson {
            try await until { await web.asked.contains("POST approve") }
        } else {
            // It was pressed, and then it did not go out.
            try await until {
                window.views(PersonButton.SpotView.self).count == 2 && live.cards.first?.isSending == false
            }
            for _ in 0..<20 { try await Task.sleep(for: .milliseconds(5)) }
            #expect(await !web.asked.contains("POST approve"))
        }
    }
}
