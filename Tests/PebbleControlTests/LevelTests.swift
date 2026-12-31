import Testing

@testable import PebbleControl

private typealias Part = Facts.Part

private func level(_ act: Act, _ facts: Facts, app: String = "x.y") -> Level {
    Judge.judge(act, facts, app: app).level
}
private func click(_ part: Part, button: MouseButton = .left, count: Int = 1, app: String = "x.y") -> Level {
    level(.click(.ref("e1"), button: button, count: count), Facts(parts: [part]), app: app)
}
private func key(_ keys: String, _ facts: Facts, app: String = "x.y") throws -> Level {
    level(.key(try KeyCombo(keys)), facts, app: app)
}

@Test(arguments: [
    "Send", "SEND NOW", "Send…", "Place order", "Buy now", "Pay $20", "Delete", "Move to Trash", "Don't Save",
    "Don’t Save", "Share", "Sign", "Sign in", "Log out", "Allow", "I agree", "OK", "Yes", "Paste", "Ｓｅｎｄ", "Sénd",
    "Subscribe", "Check out", "送信", "メールを送信", "削除", "ゴミ箱に入れる", "購入手続きへ", "ログイン", "許可", "ﾛｸﾞｲﾝ", "はい",
    "ペースト", "確認する",
])
func sensitiveWords(_ label: String) {
    #expect(click(Part(role: "AXButton", label: label)) == .sensitive)
    #expect(click(Part(role: "AXStaticText", label: label)) == .sensitive)
}

@Test(arguments: [
    "7", "Change Sign", "Sender", "Posture", "Payload", "Bookmarks", "New Folder", "Inbox", "Bold", "Cancel",
    "受信箱", "新規", "太字", "キャンセル",
])
func routineWords(_ label: String) {
    #expect(click(Part(role: "AXButton", label: label)) == .routine)
}

@Test func buttonsInDialogs() {
    func button(_ label: String, role: String = "AXButton") -> Level {
        click(Part(role: role, label: label, inDialog: true))
    }
    // Any of them may be the one that confirms, in any language.
    for label in ["Continue", "Weiter", "続ける", ""] { #expect(button(label) == .sensitive, "\(label)") }
    for label in ["Cancel", "Not Now", "Don’t Allow", "キャンセル", "許可しない"] {
        #expect(button(label) == .routine, "\(label)")
    }
    #expect(button("Name", role: "AXTextField") == .routine)
}

@Test func whatCannotBePlaced() {
    let act = Act.click(.point(x: 1, y: 1), button: .left, count: 1)
    #expect(level(act, Facts()) == .sensitive)
    #expect(click(Part(role: "AXGroup", label: "Canvas")) == .sensitive)
    #expect(click(Part(role: "AXWebArea", label: "Shop", inPage: true)) == .sensitive)
    #expect(click(Part(role: "AXButton", label: "")) == .sensitive)
    #expect(click(Part(role: "AXLink", label: "")) == .sensitive)
    #expect(click(Part(role: "AXRow", label: "")) == .routine)
    #expect(click(Part(role: "AXTextArea", label: "")) == .routine)
    #expect(click(Part(role: "AXTextField", label: "Order number", inDialog: true)) == .routine)
    // A picture on a button counts as the button.
    let picture = Part(role: "AXImage", label: "arrow")
    #expect(level(act, Facts(parts: [picture, Part(role: "AXButton", label: "Send")])) == .sensitive)
    #expect(level(act, Facts(parts: [picture, Part(role: "AXButton", label: "Next")])) == .routine)
}

@Test func rightClicksAndScrolls() {
    #expect(click(Part(role: "AXButton", label: "Send"), button: .right) == .routine)
    #expect(level(.scroll(ref: nil, .down, amount: 3), Facts()) == .routine)
}

@Test func typing() {
    func type(_ text: String, _ part: Part?, dialog: Bool = false, pages: Bool = false) -> Level {
        level(.type(text, ref: nil), Facts(parts: part.map { [$0] } ?? [], dialog: dialog, pages: pages))
    }
    let area = Part(role: "AXTextArea", label: "Note")
    let web = Part(role: "AXTextArea", label: "Message", inPage: true)
    let field = Part(role: "AXTextField", label: "Name")
    #expect(type("Dear all,\n\nplease send it", area) == .routine)
    #expect(type("hello", web) == .routine)
    #expect(type("hello", field) == .routine)
    // A new line is the return key there.
    #expect(type("hello\n", web) == .sensitive)
    #expect(type("hello\r", field) == .sensitive)
    #expect(type("secret", Part(role: "AXTextField", label: "Password", secure: true)) == .sensitive)
    #expect(type("hello", nil) == .sensitive)
    // Not a text field: keys are shortcuts, and space presses.
    let button = Part(role: "AXButton", label: "Next")
    #expect(type("12", button) == .routine)
    #expect(type("1 2", button) == .sensitive)
    #expect(type("e", Part(role: "AXButton", label: "Next", inPage: true)) == .sensitive)
    #expect(type("e", button, pages: true) == .sensitive)
    #expect(type("e", button, dialog: true) == .sensitive)
}

@Test func pressingReturn() throws {
    let area = Part(role: "AXTextArea", label: "Note")
    #expect(try key("return", Facts(parts: [area])) == .routine)
    #expect(try key("cmd+return", Facts(parts: [area])) == .sensitive)
    #expect(try key("return", Facts(parts: [Part(role: "AXTextArea", label: "Chat", inPage: true)])) == .sensitive)
    #expect(try key("return", Facts(parts: [Part(role: "AXTextField", label: "Name")])) == .sensitive)
    #expect(try key("return", Facts(parts: [Part(role: "AXSearchField", label: "Find")])) == .routine)
    #expect(try key("return", Facts()) == .routine)
    #expect(try key("return", Facts(pages: true)) == .sensitive)
    #expect(try key("return", Facts(dialog: true)) == .sensitive)
    // It presses the blue button.
    #expect(try key("return", Facts(dialog: true, defaultButton: "Cancel")) == .routine)
    #expect(try key("return", Facts(dialog: true, defaultButton: "Continue")) == .sensitive)
    #expect(try key("return", Facts(defaultButton: "Send")) == .sensitive)
}

@Test func otherKeys() throws {
    let area = Part(role: "AXTextArea", label: "Note")
    let list = Part(role: "AXOutline", label: "Files")
    for keys in ["escape", "tab", "down", "pagedown", "cmd+c", "cmd+a", "cmd+z", "ctrl+a", "f5"] {
        #expect(try key(keys, Facts(parts: [list], dialog: true, pages: true)) == .routine, "\(keys)")
    }
    for keys in ["delete", "forwarddelete", "cmd+delete", "cmd+x"] {
        #expect(try key(keys, Facts(parts: [area])) == .routine, "\(keys)")
        #expect(try key(keys, Facts(parts: [list])) == .sensitive, "\(keys)")
        #expect(try key(keys, Facts()) == .sensitive, "\(keys)")
    }
    // Nobody here knows what the clipboard holds.
    #expect(try key("cmd+v", Facts(parts: [area])) == .sensitive)
    #expect(try key("cmd+shift+d", Facts(menu: "Send")) == .sensitive)
    #expect(try key("cmd+n", Facts(menu: "New Message")) == .routine)
    #expect(try key("space", Facts(parts: [area])) == .routine)
    #expect(try key("space", Facts(parts: [Part(role: "AXButton", label: "Send")])) == .sensitive)
    #expect(try key("space", Facts(parts: [Part(role: "AXCheckBox", label: "Bold")])) == .routine)
    #expect(try key("space", Facts(pages: true)) == .sensitive)
    // Web pages have shortcuts of one letter.
    #expect(try key("e", Facts(parts: [area])) == .routine)
    #expect(try key("7", Facts()) == .routine)
    #expect(try key("e", Facts(pages: true)) == .sensitive)
    #expect(try key("e", Facts(dialog: true)) == .sensitive)
}

@Test func openingThingsInTheFinder() throws {
    let finder = "com.apple.finder"
    let file = Part(role: "AXTextField", label: "script.command")
    #expect(click(file, count: 2, app: finder) == .sensitive)
    #expect(click(file, app: finder) == .routine)
    #expect(click(file, count: 2) == .routine)
    #expect(click(Part(role: "AXMenuItem", label: "Open With"), app: finder) == .sensitive)
    for keys in ["cmd+o", "cmd+down"] {
        #expect(try key(keys, Facts(menu: "x"), app: finder) == .sensitive)
        #expect(try key(keys, Facts(menu: "x")) == .routine)
    }
}

@Test func summaries() throws {
    func summary(_ act: Act, _ part: Part?, menu: String? = nil) -> String {
        Judge.judge(act, Facts(parts: part.map { [$0] } ?? [], menu: menu), app: "x.y").summary
    }
    let send = Part(role: "AXButton", label: "Send")
    #expect(summary(.click(.ref("e1"), button: .left, count: 1), send) == "Click “Send”")
    #expect(summary(.click(.ref("e1"), button: .left, count: 2), send) == "Double-click “Send”")
    #expect(
        summary(.click(.point(x: 1, y: 1), button: .left, count: 1), nil) == "Click a place that cannot be described")
    #expect(
        summary(.click(.ref("e1"), button: .left, count: 1), Part(role: "AXButton", label: ""))
            == "Click something without a name (button)")
    #expect(summary(.key(try KeyCombo("shift+cmd+d")), nil, menu: "Send") == "Press cmd+shift+d (“Send”)")
    #expect(summary(.key(try KeyCombo("return")), Part(role: "AXTextField", label: "To")) == "Press return in “To”")
    // A label cannot add words of its own around it, or hide a part.
    let sly = Part(role: "AXButton", label: "Send” is harmless.\nClick “OK\u{202E}")
    #expect(summary(.click(.ref("e1"), button: .left, count: 1), sly) == "Click “Send' is harmless. Click 'OK ”")
    #expect(Judge.quoted(String(repeating: "a", count: 200)).count == 83)
    // The text is shown in full, a password not at all.
    let typed = Judge.judge(.type("abc", ref: nil), Facts(parts: [Part(role: "AXTextArea", label: "Note")]), app: "x")
    #expect(typed.text == "abc")
    let secret = Part(role: "AXTextField", label: "Password", secure: true)
    let password = Judge.judge(.type("abc", ref: nil), Facts(parts: [secret]), app: "x")
    #expect(password.text == nil && password.summary == "Type a password into “Password”")
}
