import AppKit
import PebbleKit

extension Press {
    /// Whose press a button is being told about right now. macOS writes into each
    /// event which process sent it, and programs cannot change that: 0 is the
    /// hardware. Without an event it came through the accessibility interface,
    /// like VoiceOver's, which counts only while VoiceOver is on.
    ///
    /// This is the second wall. A program with accessibility rights can still get
    /// around it; what stops agents is that pebble's own app is blocked for them.
    @MainActor static func now(
        event: NSEvent? = NSApp.currentEvent, isVoiceOverOn: Bool = NSWorkspace.shared.isVoiceOverEnabled,
        time: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Press {
        guard let event, [.leftMouseDown, .leftMouseUp, .keyDown, .keyUp].contains(event.type),
            // An old event says nothing about this press, and each counts once.
            abs(time - event.timestamp) < 1, used != event.timestamp
        else { return Press(source: isVoiceOverOn ? .assistant : .software) }
        used = event.timestamp
        let isRepeat = event.type == .keyDown && event.isARepeat
        guard let sent = event.cgEvent, sent.getIntegerValueField(.eventSourceUnixProcessID) == 0,
            sent.getIntegerValueField(.eventSourceUserID) == 0
        else { return Press(source: .software, isHeld: isRepeat) }
        return Press(source: .person, isHeld: isRepeat)
    }
    @MainActor private static var used: TimeInterval?
}
