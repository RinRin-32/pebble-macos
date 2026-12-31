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

@Test(arguments: ["cmd+shift+q", "ctrl+cmd+q", "cmd+alt+shift+q", "cmd+alt+esc"])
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
        TextChunks.keystrokes("ab\n👍🏽\tc\r\n") == [
            .text("a"), .text("b"), .returnKey, .text("👍🏽"), .tabKey, .text("c"), .returnKey,
        ])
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
    let one = ScreenWindow(id: 1, frame: frame, title: "One")
    let two = ScreenWindow(id: 2, frame: frame, title: "Two")
    let unnamed = ScreenWindow(id: 3, frame: frame, title: nil)
    #expect(ScreenWindow.match(frame: frame, title: "?", in: [one]) == one)
    #expect(ScreenWindow.match(frame: frame, title: "Two", in: [one, two]) == two)
    #expect(ScreenWindow.match(frame: frame, title: "Two", in: [unnamed, unnamed]) == nil)
    #expect(ScreenWindow.match(frame: frame.offsetBy(dx: 5, dy: 0), title: "One", in: [one]) == nil)
}

@Test func passwordFields() {
    #expect(WindowReader.isSecure(role: "AXTextField", subrole: "AXSecureTextField"))
    #expect(!WindowReader.isSecure(role: "AXTextField", subrole: nil))
}
