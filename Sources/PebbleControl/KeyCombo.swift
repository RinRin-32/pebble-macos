import PebbleProtocol

/// `cmd+n`, `shift+tab`, `return`.
public struct KeyCombo: Equatable, Sendable {
    public struct Modifiers: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let command = Modifiers(rawValue: 1)
        public static let shift = Modifiers(rawValue: 2)
        public static let option = Modifiers(rawValue: 4)
        public static let control = Modifiers(rawValue: 8)
    }

    /// A name from `named`, or one character in lower case.
    public let key: String
    public let modifiers: Modifiers

    /// Keys with a fixed place on every keyboard, as virtual key codes.
    static let named: [String: UInt16] = [
        "return": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53, "forwarddelete": 117,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97,
        "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ]
    private static let aliases = [
        "enter": "return", "esc": "escape", "backspace": "delete", " ": "space", "plus": "+",
        "arrowleft": "left", "arrowright": "right", "arrowup": "up", "arrowdown": "down",
    ]
    private static let modifierNames: [String: Modifiers] = [
        "cmd": .command, "command": .command, "meta": .command, "shift": .shift,
        "alt": .option, "option": .option, "opt": .option, "ctrl": .control, "control": .control,
    ]

    init(key: String) {
        self.key = key
        modifiers = []
    }

    public init(_ text: String) throws {
        var parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        // "cmd++" is cmd and plus.
        if parts.count >= 2, parts.suffix(2) == ["", ""] { parts.replaceSubrange((parts.count - 2)..., with: ["+"]) }
        let last = parts.removeLast()
        let key = Self.aliases[last] ?? last
        let isPlain = key.count == 1 && !TextChunks.holdsKeys(key) && !key.contains(where: \.isWhitespace)
        guard Self.named[key] != nil || isPlain else {
            throw DeviceError(.failed, "Unknown key in \(text).")
        }
        var modifiers: Modifiers = []
        for part in parts {
            guard let modifier = Self.modifierNames[part] else {
                throw DeviceError(.failed, "Unknown key in \(text).")
            }
            modifiers.insert(modifier)
        }
        self.key = key
        self.modifiers = modifiers
        if key == "f12" || modifiers.isSuperset(of: [.command, .option]) && DeveloperTools.keys.contains(key) {
            throw DeveloperTools.refused(.unsupported)
        }
        if isForTheMac { throw DeviceError(.unsupported, "\(text) controls the Mac, not the app.") }
    }

    /// Log out, lock, Force Quit and Hide Others sit in every app's menus;
    /// control and F1 to F8 move the keyboard to the menu bar, Dock and so on.
    private var isForTheMac: Bool {
        if modifiers.contains(.control), (1...8).contains(where: { key == "f\($0)" }) { return true }
        guard modifiers.contains(.command) else { return false }
        return switch key {
        case "q": modifiers.contains(.shift) || modifiers.contains(.control)
        case "escape", "h": modifiers.contains(.option)
        default: false
        }
    }

    /// Whether this could be a shortcut of a menu, a service or the Mac.
    var mayBeShortcut: Bool {
        !modifiers.isDisjoint(with: [.command, .control, .option]) || key.count > 1 && key.hasPrefix("f")
    }

    /// Shortcuts that may go to an app that has no menu entry for them. All
    /// others may belong to a service, whose menu is empty until it is opened.
    var isSafeWithoutMenu: Bool {
        if modifiers.contains(.command) {
            let edits: Set<String> = ["left", "right", "up", "down", "z"]
            let plain: Set<String> = ["a", "b", "c", "f", "i", "k", "u", "v", "x", "return", "delete"]
            return modifiers == .command && plain.union(edits).contains(key)
                || modifiers == [.command, .shift] && edits.contains(key)
        }
        // Moving and deleting in text, and the next tab.
        let rest = modifiers.subtracting(.shift)
        if rest == .control { return ["a", "b", "d", "e", "f", "h", "k", "n", "p", "t", "y", "tab"].contains(key) }
        if rest == .option { return ["left", "right", "up", "down", "delete", "return"].contains(key) }
        return rest.isEmpty
    }
}
