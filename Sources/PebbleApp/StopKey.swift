import Carbon.HIToolbox

/// The global Stop shortcut, ⌃⌥⌘ and period. A Carbon hot key works in every
/// app and needs no macOS permission.
@MainActor
final class StopKey {
    static let label = "⌃⌥⌘ and the period key"
    /// False when another app already has the shortcut.
    private(set) var isRegistered = false
    /// How to stop, for Settings.
    static func hint(isRegistered: Bool) -> String {
        isRegistered
            ? "To stop it at any time, press \(label)."
            : "To stop it at any time, use the menu bar. Another app has taken the shortcut \(label)."
    }
    private var hotKey: EventHotKeyRef?
    fileprivate let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let handler: EventHandlerUPP = { _, _, context in
            // Carbon calls this on the main thread.
            MainActor.assumeIsolated {
                Unmanaged<StopKey>.fromOpaque(context!).takeUnretainedValue().action()
            }
            return noErr
        }
        // Lives as long as the app, so the unretained pointer stays valid.
        InstallEventHandler(
            GetApplicationEventTarget(), handler, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), nil)
        let id = EventHotKeyID(signature: 0x7062_626C, id: 1)
        isRegistered =
            RegisterEventHotKey(
                UInt32(kVK_ANSI_Period), UInt32(controlKey | optionKey | cmdKey), id,
                GetApplicationEventTarget(), 0, &hotKey) == noErr
    }
}
