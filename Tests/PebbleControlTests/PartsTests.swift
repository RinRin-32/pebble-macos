import CoreGraphics
import PebbleProtocol
import Testing

@testable import PebbleControl

@Test func keys() throws {
    #expect(try KeyCombo("return") == KeyCombo(key: "return"))
    #expect(try KeyCombo("Cmd+N").modifiers == .command)
    #expect(try KeyCombo("Cmd+N").key == "n")
    #expect(try KeyCombo("cmd++").key == "+")
    #expect(try KeyCombo("+").key == "+")
    #expect(try KeyCombo("ctrl+alt+shift+esc").modifiers == [.control, .option, .shift])
}

@Test(arguments: ["", "cmd+", "hyper+a", "abc", "a+b"])
func notKeys(_ text: String) { #expect(throws: DeviceError.self) { try KeyCombo(text) } }

@Test(arguments: [
    "cmd+shift+q", "ctrl+cmd+q", "cmd+alt+shift+q", "cmd+alt+esc", "cmd+alt+h", "cmd+alt+i", "cmd+alt+j",
    "cmd+alt+c", "f12", "ctrl+f1", "ctrl+shift+f8",
])
func keysForTheMac(_ text: String) {
    #expect { try KeyCombo(text) } throws: { ($0 as? DeviceError)?.code == .unsupported }
}

@Test func commands() throws {
    func parse(_ action: Action, _ params: [String: JSONValue]) throws -> Command {
        try Command(action, .object(params))
    }
    #expect(try parse(.observe, ["app": .string("x")]) == .observe(app: "x", screenshot: false))
    #expect(
        try parse(.click, ["capture_id": .string("c"), "x": .int(3), "y": .double(4.5)])
            == .act(.click(.point(x: 3, y: 4.5), button: .left, count: 1), capture: "c", screenshot: nil))
    #expect(
        try parse(
            .scroll,
            ["capture_id": .string("c"), "direction": .string("down"), "new": .bool(true), "screenshot": .bool(false)])
            == .act(.scroll(ref: nil, .down, amount: 3), capture: "c", screenshot: false))
    let wrong: [(Action, [String: JSONValue])] = [
        (.observe, [:]), (.click, ["capture_id": .string("c")]), (.click, ["ref": .string("e1")]),
        (.click, ["capture_id": .string("c"), "ref": .string("e1"), "x": .int(1), "y": .int(1)]),
        (.click, ["capture_id": .string("c"), "ref": .string("e1"), "count": .int(99)]),
        (.click, ["capture_id": .string("c"), "ref": .string("e1"), "button": .string("middle")]),
        (.type, ["capture_id": .string("c")]), (.scroll, ["capture_id": .string("c"), "direction": .string("in")]),
        (.observe, ["app": .int(4)]),
    ]
    for (action, params) in wrong {
        #expect { try parse(action, params) } throws: { ($0 as? DeviceError)?.code == .failed }
    }
    #expect { try parse(.calendarList, [:]) } throws: { ($0 as? DeviceError)?.code == .unsupported }
}

@Test func textIsSplitWithoutLosingAnything() {
    let text = String(repeating: "Grüße 👩‍👩‍👧‍👦 an alle. ", count: 40)
    let chunks = TextChunks.split(text)
    #expect(chunks.joined() == text)
    #expect(chunks.allSatisfy { $0.utf16.count <= TextChunks.limit })
    #expect(TextChunks.split("").isEmpty)
    #expect(
        TextChunks.keystrokes("ab\n👍🏽c\r\n") == [.text("a"), .text("b"), .returnKey, .text("👍🏽"), .text("c"), .returnKey])
}

@Test func pixelsAndPoints() throws {
    let window = CGRect(x: 100, y: 50, width: 2880, height: 1000)
    let scale = Scale(window: window.size)
    #expect((scale.width, scale.height) == (1440, 500))
    let place = try #require(scale.pixels(CGRect(x: 80, y: 150, width: 220, height: 20), in: window))
    #expect(place == (0, 50, 100, 10))
    #expect(scale.pixels(CGRect(x: 0, y: 0, width: 50, height: 50), in: window) == nil)
    #expect(scale.point(x: 0, y: 0, in: window) == CGPoint(x: 101, y: 51))
    #expect(scale.point(x: 1440, y: 0, in: window) == nil)
    #expect(scale.point(x: -1, y: 0, in: window) == nil)
}

@Test func findingTheWindow() {
    let frame = CGRect(x: 0, y: 0, width: 100, height: 100)
    func window(_ id: CGWindowID, _ title: String?, onScreen: Bool = true) -> ScreenWindow {
        ScreenWindow(id: id, frame: frame, title: title, onScreen: onScreen)
    }
    func match(_ title: String, _ windows: ScreenWindow...) -> CGWindowID? {
        ScreenWindow.match(frame: frame, title: title, in: windows)?.id
    }
    #expect(match("One", window(1, "One")) == 1)
    #expect(match("Two", window(1, "One"), window(2, "Two"), window(3, "")) == 2)
    // The only one there, but with another title: it is not the one.
    #expect(match("Two", window(1, "One")) == nil)
    // The one that is meant is hidden, also when another lies in its place.
    #expect(match("Two", window(1, "One"), window(2, "Two", onScreen: false)) == nil)
    #expect(match("Two", window(1, "Two"), window(2, "Two", onScreen: false)) == nil)
    // Without Screen Recording there are no titles.
    #expect(match("One", window(1, nil)) == 1)
    #expect(match("One", window(1, nil), window(2, nil, onScreen: false)) == nil)
    #expect(ScreenWindow.match(frame: frame.offsetBy(dx: 5, dy: 0), title: "One", in: [window(1, "One")]) == nil)
}

@Test func passwordFields() {
    #expect(Reading.isSecure(["AXRole": "AXTextField", "AXSubrole": "AXSecureTextField"]))
    #expect(!Reading.isSecure(["AXRole": "AXTextField", "AXSubrole": "AXSearchField"]))
    #expect(!Reading.isSecure(["AXRole": "AXTextField"]))
    // What cannot be read counts as one.
    #expect(Reading.isSecure(["AXRole": "AXTextField", "AXSubrole": Unreadable()]))
    #expect(Reading.isSecure(["AXRole": Unreadable()]))
    for role in ["AXGroup", "AXUnknown", "AXMenuButton", "AXCheckBox"] {
        #expect(Reading.isSecure(["AXRole": role, "AXSubrole": Unreadable()]), "\(role)")
    }
    #expect(Reading.isSecure(["AXRole": "AXButton", "AXSubrole": "AXSecureTextField"]))
    #expect(!Reading.isSecure(["AXRole": "AXButton", "AXSubrole": Unreadable()]))
    #expect(Reading.isSecure([:]))
}

@Test func shortcutsWithoutAMenu() throws {
    for safe in [
        "cmd+c", "cmd+shift+z", "cmd+return", "ctrl+a", "ctrl+tab", "alt+left", "alt+shift+right", "shift+tab", "f2",
    ] {
        #expect(try KeyCombo(safe).isSafeWithoutMenu, "\(safe)")
    }
    for other in ["cmd+shift+m", "cmd+alt+x", "cmd+space", "cmd+ctrl+d", "ctrl+alt+x", "ctrl+x", "ctrl+up", "alt+x"] {
        #expect(try !KeyCombo(other).isSafeWithoutMenu, "\(other)")
    }
}

@Test(arguments: ["\u{3}", "\u{8}", "\u{1B}", "\u{7F}", "\u{85}", "\u{2028}", "\u{F700}", "\u{F728}", "\u{F8FF}"])
func textThatIsReallyAKey(_ character: String) {
    func code(_ action: Action, _ name: String, _ value: String) -> ErrorCode? {
        do { _ = try Command(action, .object(["capture_id": .string("c"), name: .string(value)])) } catch {
            return (error as? DeviceError)?.code
        }
        return nil
    }
    #expect(code(.type, "text", "ab\(character)c") == .failed)
    #expect(code(.key, "keys", character) == .failed)
    #expect(code(.key, "keys", "cmd+\(character)") == .failed)
}

@Test func ordinaryTextIsText() {
    for text in ["a\nb\r\nc\td", "héllo 👍🏽", "日本語", "\u{E000}", "a\u{200D}b"] { #expect(!TextChunks.holdsKeys(text)) }
    for key in ["\n", "\t", "\u{A0}"] { #expect(throws: DeviceError.self) { try KeyCombo(key) } }
}
