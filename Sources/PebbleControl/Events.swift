import AppKit
import Carbon.HIToolbox
import PebbleProtocol

/// Mouse and keyboard events for one process, through public calls only. They
/// do not move the pointer or reach any other app.
///
/// Sending the window's number along, places counted inside the window since
/// macOS 27, and a move before a press follow what Cua Driver does (https://github.com/trycua/cua, MIT); no code is taken from it.
enum Events {
    static func click(_ point: CGPoint, window: ScreenWindow, pid: pid_t, button: MouseButton, number: Int) throws {
        let (down, up): (NSEvent.EventType, NSEvent.EventType) =
            button == .left ? (.leftMouseDown, .leftMouseUp) : (.rightMouseDown, .rightMouseUp)
        let events = try [
            mouse(.mouseMoved, point, window, count: 0), mouse(down, point, window, count: number),
            mouse(up, point, window, count: number),
        ]
        for event in events {
            event.postToPid(pid)
            usleep(20_000)
        }
    }

    static func scroll(_ point: CGPoint, window: ScreenWindow, pid: pid_t, direction: Direction) throws {
        let lines: (y: Int32, x: Int32) =
            switch direction {
            case .up: (3, 0)
            case .down: (-3, 0)
            case .left: (0, 3)
            case .right: (0, -3)
            }
        // A plain scroll event cannot name a window; a mouse event turned into one can.
        let event = try mouse(.mouseMoved, point, window, count: 0)
        event.type = .scrollWheel
        for (line, fixed, pixel, amount) in [
            (
                CGEventField.scrollWheelEventDeltaAxis1, CGEventField.scrollWheelEventFixedPtDeltaAxis1,
                CGEventField.scrollWheelEventPointDeltaAxis1, lines.y
            ),
            (
                .scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventPointDeltaAxis2,
                lines.x
            ),
        ] {
            event.setIntegerValueField(line, value: Int64(amount))
            event.setDoubleValueField(fixed, value: Double(amount))
            event.setIntegerValueField(pixel, value: Int64(amount) * 10)
        }
        event.postToPid(pid)
    }

    static func key(_ combo: KeyCombo, pid: pid_t) throws {
        guard let code = code(for: combo.key) else {
            throw DeviceError(.failed, "This keyboard has no key \(combo.key).")
        }
        try press(code, pid: pid) { $0.flags = combo.modifiers.flags }
    }

    static func text(_ text: String, pid: pid_t) throws {
        let units = Array(text.utf16)
        try press(0, pid: pid) {
            $0.flags = []
            $0.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        }
    }

    private static func press(_ code: UInt16, pid: pid_t, _ prepare: (CGEvent) -> Void) throws {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
            let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
        else { throw failed }
        for event in [down, up] {
            prepare(event)
            event.postToPid(pid)
        }
    }

    private static func mouse(
        _ type: NSEvent.EventType, _ point: CGPoint, _ window: ScreenWindow, count: Int
    ) throws -> CGEvent {
        var place = point
        if #available(macOS 27, *) {
            place = CGPoint(x: point.x - window.frame.minX, y: point.y - window.frame.minY)
        }
        // AppKit counts from the bottom of the first screen.
        let height = CGDisplayBounds(CGMainDisplayID()).height
        guard
            let event = NSEvent.mouseEvent(
                with: type, location: CGPoint(x: place.x, y: height - place.y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(window.id), context: nil,
                eventNumber: 0, clickCount: count, pressure: type == .leftMouseDown ? 1 : 0)?.cgEvent
        else { throw failed }
        event.flags = []
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.id))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.id))
        return event
    }

    private static var failed: DeviceError { DeviceError(.failed, "macOS did not make the event.") }

    /// The key that types this character on the keyboard in use, without modifiers.
    static func code(for key: String) -> UInt16? {
        if let code = KeyCombo.named[key] { return code }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
            let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            return (UInt16(0)..<128).first { code in
                var dead: UInt32 = 0
                var length = 0
                var units = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(
                    layout, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, units.count, &length, &units)
                return status == noErr && length > 0 && String(utf16CodeUnits: units, count: length) == key
            }
        }
    }
}

extension KeyCombo.Modifiers {
    var flags: CGEventFlags {
        var flags: CGEventFlags = []
        if contains(.command) { flags.insert(.maskCommand) }
        if contains(.shift) { flags.insert(.maskShift) }
        if contains(.option) { flags.insert(.maskAlternate) }
        if contains(.control) { flags.insert(.maskControl) }
        return flags
    }
}
