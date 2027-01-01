import AppKit
import PebbleKit
import SwiftUI

/// Knows which event it is handing to a window right now. macOS keeps the last
/// one as the current event, also long after it was handled.
final class PebbleApplication: NSApplication {
    private(set) static var handled: NSEvent?

    static func handle(_ event: NSEvent, _ body: () -> Void) {
        handled = event
        // Not the one before: a window that waits for an answer has been in between.
        defer { handled = nil }
        body()
    }

    override func sendEvent(_ event: NSEvent) { Self.handle(event) { super.sendEvent(event) } }
}

extension Press {
    /// Whose press a button is being told about right now. macOS writes into each
    /// event which process sent it, and programs cannot change that: 0 is the
    /// hardware. Without an event it came through the accessibility interface,
    /// like VoiceOver's, which counts only while VoiceOver is on.
    ///
    /// `button`: a click has to be on it.
    ///
    /// This is the second wall. A program with accessibility rights can still get
    /// around it; what stops agents is that pebble's own app is blocked for them.
    @MainActor static func now(
        on button: NSView?, isVoiceOverOn: Bool = NSWorkspace.shared.isVoiceOverEnabled,
        time: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Press {
        guard let event = current, [.leftMouseDown, .leftMouseUp, .keyDown, .keyUp].contains(event.type),
            abs(time - event.timestamp) < 1, used != event.timestamp, event.isKey || event.isOn(button)
        else { return Press(source: isVoiceOverOn ? .assistant : .software) }
        // Each counts once.
        used = event.timestamp
        let isRepeat = event.type == .keyDown && event.isARepeat
        guard let sent = event.cgEvent, sent.getIntegerValueField(.eventSourceUnixProcessID) == 0,
            sent.getIntegerValueField(.eventSourceUserID) == 0
        else { return Press(source: .software, isHeld: isRepeat) }
        return Press(source: .person, isHeld: isRepeat)
    }
    @MainActor private static var used: TimeInterval?

    /// Some buttons wait for the mouse to go up while they handle that it went down.
    @MainActor private static var current: NSEvent? {
        guard let event = PebbleApplication.handled else { return nil }
        if event.type == .leftMouseDown, let last = NSApp?.currentEvent, last.type == .leftMouseUp,
            last.timestamp >= event.timestamp
        {
            return last
        }
        return event
    }
}

extension NSEvent {
    fileprivate var isKey: Bool { type == .keyDown || type == .keyUp }
    @MainActor fileprivate func isOn(_ view: NSView?) -> Bool {
        guard let view, let window = view.window, window === self.window else { return false }
        return view.bounds.contains(view.convert(locationInWindow, from: nil))
    }
}

/// A button that says who pressed it.
struct PersonButton: View {
    /// Lies behind the button and is as large.
    final class SpotView: NSView {}
    private final class Place { weak var view: SpotView? }
    private struct Spot: NSViewRepresentable {
        let place: Place
        func makeNSView(context: Context) -> SpotView {
            let view = SpotView()
            place.view = view
            return view
        }
        func updateNSView(_ view: SpotView, context: Context) { place.view = view }
    }
    let title: String
    let role: ButtonRole?
    let action: (Press) -> Void
    @State private var place = Place()

    init(_ title: String, role: ButtonRole? = nil, action: @escaping (Press) -> Void) {
        (self.title, self.role, self.action) = (title, role, action)
    }

    var body: some View {
        Button(title, role: role) { action(.now(on: place.view)) }.background(Spot(place: place))
    }
}

/// Tells whether the window of a view can be seen: not closed, in the Dock or
/// behind others. And when it comes to the front.
struct WindowWatch: NSViewRepresentable {
    final class Watcher: NSView {
        var changed: (_ isVisible: Bool) -> Void = { _ in }
        var cameToFront: () -> Void = {}

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }
            center.addObserver(
                self, selector: #selector(look), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            center.addObserver(
                self, selector: #selector(becameKey), name: NSWindow.didBecomeKeyNotification, object: window)
            // Not while SwiftUI is still building the view.
            Task { look() }
        }
        @objc private func look() { changed(window?.occlusionState.contains(.visible) == true) }
        @objc private func becameKey() { cameToFront() }
    }
    let changed: (_ isVisible: Bool) -> Void
    let cameToFront: () -> Void

    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) { (view.changed, view.cameToFront) = (changed, cameToFront) }
}
