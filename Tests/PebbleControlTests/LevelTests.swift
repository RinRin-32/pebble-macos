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

/// Known words count whatever they stand on, also in a list or a menu.
@Test(arguments: [
    "Send", "SEND NOW", "Send…", "Sending", "Resend", "Repost", "Reply All", "Place order", "Buy now", "Pay $20",
    "Proceed to payment", "Get", "Redeem", "Renew", "Upgrade", "Start Trial", "Delete", "Deleting", "Move to Trash",
    "Move to Bin", "Don't Save", "Don’t Save", "Share", "Sharing", "Sign", "Sign in", "Log out", "Allow", "I agree",
    "Unlock", "OK", "Yes", "Paste", "Ｓｅｎｄ", "Sénd", "Subscribe", "Check out",
    "送信", "送る", "転送", "返信", "申請", "応募する", "削除", "消す", "捨てる", "ゴミ箱に入れる", "買う", "課金する", "振り込み", "購入手続きへ",
    "Quit", "Force Quit", "Log Off", "Sleep", "Junk", "Forget This Device", "迷惑メール", "終了", "強制終了",
    "Eject", "Shut Down…", "Restart", "Archive", "Mark as Spam", "Block",
    "取り出す", "システム終了…", "再起動", "アーカイブ", "迷惑メールにする", "ブロック", "ポストする", "シェア", "ツイート", "ログイン", "許可", "ﾛｸﾞｲﾝ", "はい", "OKする",
    "ペースト", "確認する",
])
func sensitiveWords(_ label: String) throws {
    #expect(Words.isSensitive(label))
    #expect(!Words.isHarmless(label))
    #expect(click(Part(role: "AXButton", label: label)) == .sensitive)
    #expect(click(Part(role: "AXStaticText", label: label, inRow: true)) == .sensitive)
    #expect(click(Part(role: "AXPopUpButton", label: label)) == .sensitive)
    #expect(try key("cmd+n", Facts(menu: label)) == .sensitive)
}

@Test(arguments: [
    "Back", "Search", "Search…", "Zoom In", "Show more", "Next page", "Cancel", "New Note", "Bold", "Expand",
    "戻る", "検索", "拡大", "もっと見る", "キャンセル", "新規メモ",
])
func harmlessWords(_ label: String) {
    #expect(click(Part(role: "AXButton", label: label)) == .routine)
    #expect(click(Part(role: "AXLink", label: label, inPage: true)) == .routine)
    // Not on something that is no button.
    for role in ["AXGroup", "AXImage", "AXWebArea"] {
        #expect(click(Part(role: role, label: label)) == .sensitive, "\(role)")
    }
}

/// What is not known to be harmless is sensitive.
@Test func whatCannotBePlaced() {
    let act = Act.click(.point(x: 1, y: 1), button: .left, count: 1)
    #expect(level(act, Facts()) == .sensitive)
    for label in ["Next", "Continue", "Weiter", "Blorp", "Sender", "Back to the shop", "続ける", "7", ""] {
        #expect(click(Part(role: "AXButton", label: label)) == .sensitive, "\(label)")
        #expect(click(Part(role: "AXLink", label: label, inPage: true)) == .sensitive, "\(label)")
    }
    for role in ["AXImage", "AXCell", "AXGroup", "AXCheckBox", "AXSlider", "AXStaticText", "AXMenuItem", "AXBlorp"] {
        #expect(click(Part(role: role, label: "")) == .sensitive, "\(role)")
        #expect(click(Part(role: role, label: "Blorp")) == .sensitive, "\(role)")
    }
}

@Test func whatOnlyShowsSomething() {
    for role in ["AXTextField", "AXTextArea", "AXPopUpButton", "AXMenuButton", "AXDisclosureTriangle", "AXRow"] {
        #expect(click(Part(role: role, label: "Blorp")) == .routine, "\(role)")
    }
    #expect(click(Part(role: "AXTextField", label: "Order number", inPage: true)) == .routine)
    #expect(click(Part(role: "AXRadioButton", label: "General", isTab: true)) == .routine)
    #expect(click(Part(role: "AXRadioButton", label: "General")) == .sensitive)
    #expect(click(Part(role: "AXRadioButton", label: "General", inPage: true, isTab: true)) == .sensitive)
    // Often a button in the row, such as a bin.
    for label in ["", "Groceries"] {
        #expect(click(Part(role: "AXImage", label: label, inRow: true)) == .sensitive)
    }
    for role in ["AXStaticText", "AXCell"] {
        #expect(click(Part(role: role, label: "", inRow: true)) == .sensitive, "\(role)")
        #expect(click(Part(role: role, label: "Groceries", inRow: true)) == .routine, "\(role)")
        // A web page calls anything a row.
        #expect(click(Part(role: role, label: "Groceries", inPage: true, inRow: true)) == .sensitive, "\(role)")
    }
    #expect(click(Part(role: "AXButton", label: "Blorp", inRow: true)) == .sensitive)
    #expect(click(Part(role: "AXPopUpButton", label: "Blorp", inPage: true)) == .sensitive)
}

@Test func everythingAtThePlaceCounts() {
    let act = Act.click(.point(x: 1, y: 1), button: .left, count: 1)
    let text = Part(role: "AXStaticText", label: "Search")
    #expect(level(act, Facts(parts: [text])) == .routine)
    #expect(level(act, Facts(parts: [text, Part(role: "AXButton", label: "Send")])) == .sensitive)
    #expect(level(act, Facts(parts: [text, Part(role: "AXButton", label: "Search")])) == .routine)
}

@Test func doubleClicks() {
    #expect(click(Part(role: "AXTextArea", label: "Note"), count: 2) == .routine)
    for part in [Part(role: "AXRow", label: ""), Part(role: "AXButton", label: "Back")] {
        #expect(click(part, count: 2) == .sensitive)
    }
}

@Test func calculatorDoesNoHarm() throws {
    let digit = Part(role: "AXButton", label: "7")
    #expect(click(digit, app: calculator) == .routine)
    #expect(click(digit, count: 2, app: calculator) == .routine)
    let display = Facts(parts: [Part(role: "AXStaticText", label: "0")])
    for keys in ["7", "return", "delete"] { #expect(try key(keys, display, app: calculator) == .routine) }
    #expect(level(.type("12*3=", ref: nil), display, app: calculator) == .routine)
    // Known words, dialogs and the clipboard are like everywhere.
    #expect(click(Part(role: "AXButton", label: "Send"), app: calculator) == .sensitive)
    #expect(click(Part(role: "AXButton", label: "7", inDialog: true), app: calculator) == .sensitive)
    #expect(try key("return", Facts(dialog: true), app: calculator) == .sensitive)
    #expect(try key("cmd+v", display, app: calculator) == .sensitive)
    #expect(click(Part(role: "AXButton", label: ""), app: calculator) == .sensitive)
}

@Test func buttonsInDialogs() {
    func button(_ label: String, role: String = "AXButton") -> Level {
        click(Part(role: role, label: label, inDialog: true))
    }
    // Any of them may be the one that confirms, also with a harmless name.
    for label in ["Continue", "Weiter", "Search", "New", "続ける", ""] { #expect(button(label) == .sensitive, "\(label)") }
    for label in ["Cancel", "Not Now", "Don’t Allow", "キャンセル", "許可しない"] {
        #expect(button(label) == .routine, "\(label)")
    }
    #expect(button("Order number", role: "AXTextField") == .routine)
    // Closing next to Cancel may lose something.
    for label in ["Close", "閉じる"] {
        let part = Part(role: "AXButton", label: label, inDialog: true)
        func close(_ others: [String]?) -> Level {
            level(.click(.ref("e1"), button: .left, count: 1), Facts(parts: [part], dialogButtons: others))
        }
        #expect(close([label]) == .routine)
        #expect(close([label, "Help"]) == .routine)
        #expect(close([label, "ヘルプ"]) == .routine)
        // Whatever the other one is called.
        for other in ["Cancel", "戻る", "Keep Editing", "No", "いいえ", ""] {
            #expect(close([label, other]) == .sensitive, "\(other)")
        }
        #expect(close(nil) == .sensitive)
        let facts = Facts(dialog: true, dialogButtons: [label, "Cancel"], defaultButton: label)
        #expect(level(.key(.returnKey), facts) == .sensitive)
    }
}

@Test func rightClicksAndScrolls() {
    #expect(click(Part(role: "AXButton", label: "Send"), button: .right) == .routine)
    #expect(level(.scroll(ref: nil, .down, amount: 3), Facts()) == .routine)
}

@Test func typing() {
    func type(_ text: String, _ part: Part?, asKeys: Bool = false, app: String = "x.y") -> Level {
        level(.type(text, ref: nil), Facts(parts: part.map { [$0] } ?? [], asKeys: asKeys), app: app)
    }
    let area = Part(role: "AXTextArea", label: "Note")
    let web = Part(role: "AXTextArea", label: "Message", inPage: true)
    let field = Part(role: "AXTextField", label: "Name")
    for part in [area, web, field] { #expect(type("hello, please send it", part, asKeys: true) == .routine) }
    // Put into a text area a line break is text, as a key it may send.
    for text in ["a\nb", "a\rb", "a\r\nb"] {
        #expect(type(text, area) == .routine)
        #expect(type(text, area, asKeys: true) == .sensitive)
        #expect(type(text, area, asKeys: true, app: "com.apple.Notes") == .routine)
        #expect(type(text, area, asKeys: true, app: "com.apple.MobileSMS") == .sensitive)
        #expect(type(text, web, asKeys: true, app: "com.apple.Notes") == .sensitive)
        #expect(type(text, field) == .sensitive)
    }
    #expect(type("secret", Part(role: "AXTextField", label: "Password", secure: true)) == .sensitive)
    // Not a text field: keys are shortcuts, and space presses.
    #expect(type("hello", nil) == .sensitive)
    for text in ["12", "1 2"] { #expect(type(text, Part(role: "AXButton", label: "Search")) == .sensitive) }
}

@Test func pressingReturn() throws {
    let area = Facts(parts: [Part(role: "AXTextArea", label: "Note")])
    // Messengers send on it, so only in known editors.
    #expect(try key("return", area) == .sensitive)
    #expect(try key("return", area, app: "com.apple.MobileSMS") == .sensitive)
    for editor in ["com.apple.Notes", "com.apple.TextEdit"] {
        #expect(try key("return", area, app: editor) == .routine)
        #expect(try key("cmd+return", area, app: editor) == .sensitive)
        let web = Facts(parts: [Part(role: "AXTextArea", label: "Note", inPage: true)])
        #expect(try key("return", web, app: editor) == .sensitive)
    }
    let search = [Part(role: "AXTextField", label: "Find", isSearch: true)]
    #expect(try key("return", Facts(parts: search)) == .routine)
    #expect(try key("return", Facts(parts: search, dialog: true)) == .sensitive)
    #expect(try key("return", Facts(parts: [Part(role: "AXTextField", label: "Name")])) == .sensitive)
    #expect(try key("return", Facts()) == .sensitive)
    // It presses the blue button.
    #expect(try key("return", Facts(dialog: true, defaultButton: "Cancel")) == .routine)
    #expect(try key("return", Facts(dialog: true, defaultButton: "Continue")) == .sensitive)
    #expect(try key("return", Facts(defaultButton: "Blorp")) == .sensitive)
    // Unless something else takes the key first.
    for part in [
        Part(role: "AXTextArea", label: "Message"), Part(role: "AXTextField", label: "Name"),
        Part(role: "AXLink", label: "Blorp", inPage: true),
    ] {
        #expect(try key("return", Facts(parts: [part], defaultButton: "Cancel")) == .sensitive)
    }
    #expect(try key("return", Facts(pages: true, defaultButton: "Cancel")) == .sensitive)
    #expect(try key("return", Facts(parts: [Part(role: "AXTable", label: "")], defaultButton: "Cancel")) == .routine)
}

@Test func otherKeys() throws {
    let area = Facts(parts: [Part(role: "AXTextArea", label: "Note")])
    let list = Facts(parts: [Part(role: "AXOutline", label: "Files")])
    for keys in [
        "escape", "tab", "shift+tab", "down", "pagedown", "cmd+c", "cmd+a", "cmd+z", "cmd+shift+z", "ctrl+tab",
    ] {
        for facts in [area, list, Facts()] { #expect(try key(keys, facts) == .routine, "\(keys)") }
    }
    // Only in text.
    for keys in [
        "delete", "forwarddelete", "cmd+x", "cmd+b", "ctrl+a", "alt+left", "e", "space",
    ] {
        #expect(try key(keys, area) == .routine, "\(keys)")
        #expect(try key(keys, list) == .sensitive, "\(keys)")
        #expect(try key(keys, Facts()) == .sensitive, "\(keys)")
    }
    // Unknown, and what the clipboard holds is unknown as well.
    for keys in ["cmd+v", "cmd+shift+v", "cmd+k", "cmd+shift+d", "cmd+1", "cmd+ctrl+n", "ctrl+return", "f5"] {
        #expect(try key(keys, area) == .sensitive, "\(keys)")
    }
    // The name of the menu entry decides first.
    #expect(try key("cmd+shift+k", Facts(menu: "New Note")) == .routine)
    for keys in ["cmd+shift+k", "cmd+n", "cmd+s", "cmd+c", "cmd+z", "ctrl+tab", "alt+left"] {
        for name in ["Blorp", "", "Launch"] {
            #expect(try key(keys, Facts(parts: area.parts, menu: name)) == .sensitive, "\(keys) \(name)")
        }
    }
    for name in [
        "Copy", "Save", "Save…", "Close Window", "Undo Typing", "Find…", "保存", "コピー", "取り消す", "取り消す - 入力",
        "ウインドウを閉じる", "タブを閉じる", "Redo Typing", "ボールド", "イタリック", "アンダーライン", "Show Fonts",
    ] {
        #expect(try key("cmd+s", Facts(menu: name)) == .routine, "\(name)")
    }
    for name in ["Undo Send", "取り消す - 送信", "ファイルを消す"] {
        #expect(try key("cmd+z", Facts(menu: name)) == .sensitive, "\(name)")
    }
    #expect(click(Part(role: "AXButton", label: "取り消す")) == .sensitive)
    #expect(try key("cmd+x", Facts(parts: area.parts, menu: "Cut")) == .routine)
    #expect(try key("cmd+x", Facts(parts: list.parts, menu: "Cut")) == .sensitive)
    // Space presses what has the focus.
    #expect(try key("space", Facts(parts: [Part(role: "AXButton", label: "Search")])) == .routine)
    #expect(try key("space", Facts(parts: [Part(role: "AXButton", label: "Blorp")])) == .sensitive)
    #expect(try key("space", Facts(parts: [Part(role: "AXCheckBox", label: "Blorp")])) == .sensitive)
}

@Test func openingThingsInTheFinder() throws {
    let finder = "com.apple.finder"
    let file = Part(role: "AXTextField", label: "script.command")
    #expect(click(file, count: 2, app: finder) == .sensitive)
    #expect(click(file, app: finder) == .routine)
    #expect(click(Part(role: "AXPopUpButton", label: "Open With"), app: finder) == .sensitive)
    #expect(click(Part(role: "AXPopUpButton", label: "Open With")) == .routine)
    #expect(try key("cmd+down", Facts(), app: finder) == .sensitive)
    #expect(try key("cmd+down", Facts()) == .routine)
    #expect(try key("cmd+n", Facts(menu: "Open"), app: finder) == .sensitive)
    // Undo moves, renames and deletes files.
    for name in ["Undo", "Undo Move of “a”", "Redo Rename", "取り消す", "やり直す"] {
        #expect(try key("cmd+z", Facts(menu: name), app: finder) == .sensitive, "\(name)")
    }
    // Whatever the keys.
    #expect(try key("cmd+y", Facts(menu: "Redo"), app: finder) == .sensitive)
    #expect(try key("cmd+y", Facts(menu: "Redo")) == .routine)
    #expect(try key("cmd+z", Facts(), app: finder) == .sensitive)
    #expect(try key("cmd+shift+z", Facts(), app: finder) == .sensitive)
    #expect(click(Part(role: "AXMenuItem", label: "Undo"), app: finder) == .sensitive)
    #expect(click(Part(role: "AXMenuItem", label: "Undo")) == .routine)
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

private let notes = "com.apple.Notes"
private func area(_ selected: Int? = 0) -> Part { Part(role: "AXTextArea", label: "Note", selected: selected) }

@Test func losingText() throws {
    let changes = ["return", "delete", "forwarddelete", "space", "e", "tab", "cmd+x", "ctrl+k"]
    for keys in changes {
        for few in [0, Judge.few] {
            #expect(try key(keys, Facts(parts: [area(few)]), app: notes) == .routine, "\(keys)")
        }
        // Too many, or it cannot be told.
        for many in [Judge.few + 1, nil] {
            #expect(try key(keys, Facts(parts: [area(many)]), app: notes) == .sensitive, "\(keys)")
        }
    }
    for role in ["AXTextArea", "AXTextField"] {
        for (selected, expected) in [(Judge.few, Level.routine), (Judge.few + 1, .sensitive), (nil, .sensitive)] {
            for inPage in [false, true] {
                let part = Part(role: role, label: "Name", inPage: inPage, selected: selected)
                #expect(level(.type("a", ref: nil), Facts(parts: [part])) == expected)
            }
        }
    }
    let all = Facts(parts: [area(500)])
    #expect(level(.type("a\nb", ref: nil), all) == .sensitive)
    #expect(try key("cmd+x", Facts(parts: [area(500)], menu: "Cut")) == .sensitive)
    // These lose nothing.
    for keys in ["left", "cmd+c", "cmd+b", "cmd+a", "escape"] { #expect(try key(keys, all) == .routine, "\(keys)") }
}

@Test func undoInAnEditor() throws {
    for name in ["Undo Paste", "Undo Delete", "取り消す - ペースト", "取り消す - 削除"] {
        for editor in [notes, "com.apple.TextEdit"] {
            #expect(try key("cmd+z", Facts(menu: name), app: editor) == .routine, "\(name)")
        }
        #expect(try key("cmd+z", Facts(menu: name)) == .sensitive, "\(name)")
    }
    for name in ["Paste", "Delete", "Redo Paste"] {
        #expect(try key("cmd+z", Facts(menu: name), app: notes) == .sensitive, "\(name)")
    }
}

// MARK: Auto

private func auto(_ act: Act, _ facts: Facts, app: String = "x.y") -> Bool { Judge.judge(act, facts, app: app).auto }
private let byRef = Act.click(.ref("e1"), button: .left, count: 1)
private let byPoint = Act.click(.point(x: 1, y: 1), button: .left, count: 1)

/// Everything that may run by itself in Auto, and that none of it does in a
/// web page or a dialog.
@Test func autoRunsOnlyInNativeWindows() throws {
    let acts: [(Act, Part, String)] = [
        (byRef, area(), "x.y"), (byRef, Part(role: "AXTextField", label: "Name"), "x.y"),
        (byRef, Part(role: "AXRadioButton", label: "General", isTab: true), "x.y"),
        (byRef, Part(role: "AXButton", label: "Back"), "x.y"),
        (byPoint, Part(role: "AXButton", label: "検索"), "x.y"),
        (byRef, Part(role: "AXButton", label: "Zoom In"), "x.y"),
        (byRef, Part(role: "AXButton", label: "7"), calculator),
        (.key(try KeyCombo("left")), area(), "x.y"), (.key(try KeyCombo("down")), area(), "x.y"),
        (.key(try KeyCombo("7")), Part(role: "AXStaticText", label: "0"), calculator),
        (.key(.returnKey), Part(role: "AXStaticText", label: "0"), calculator),
        (.type("1+2", ref: nil), Part(role: "AXStaticText", label: "0"), calculator),
        (.type("a\nb", ref: nil), area(), notes), (.type("a", ref: "e1"), area(), "com.apple.TextEdit"),
        (.key(try KeyCombo("e")), area(), notes), (.key(.returnKey), area(), notes),
    ]
    for (act, part, app) in acts {
        #expect(auto(act, Facts(parts: [part]), app: app), "\(act) \(part.role)")
        // Electron apps show pages, too.
        #expect(!auto(act, Facts(parts: [part], pages: true), app: app), "\(act)")
        #expect(!auto(act, Facts(parts: [part], dialog: true), app: app), "\(act)")
        for change in [\Part.inPage, \.inDialog, \.secure] {
            var other = part
            other[keyPath: change] = true
            #expect(!auto(act, Facts(parts: [other]), app: app), "\(act)")
        }
        // Nothing is known about the place.
        #expect(!auto(act, Facts(), app: app), "\(act)")
    }
    #expect(auto(.scroll(ref: nil, .down, amount: 3), Facts(dialog: true, pages: true)))
    #expect(auto(.key(try KeyCombo("cmd+f")), Facts(menu: "Find…")))
}

@Test func whatAutoStillAsks() throws {
    // Routine, but only with a yes.
    for (label, role) in [
        ("Copy", "AXButton"), ("Cancel", "AXButton"), ("Undo", "AXButton"), ("New Note", "AXButton"),
        ("Search", "AXMenuButton"), ("Search", "AXPopUpButton"), ("Back", "AXMenuItem"), ("Blorp", "AXPopUpButton"),
        ("Blorp", "AXRow"), ("Blorp", "AXComboBox"), ("Blorp", "AXDisclosureTriangle"),
    ] {
        for app in ["x.y", calculator] where !(app == calculator && role == "AXButton") {
            let facts = Facts(parts: [Part(role: role, label: label)])
            #expect(level(byRef, facts, app: app) == .routine, "\(label) \(role)")
            #expect(!auto(byRef, facts, app: app), "\(label) \(role)")
        }
    }
    let back = Part(role: "AXButton", label: "Back")
    // Rows, also when what is in them looks harmless.
    for part in [
        Part(role: "AXCell", label: "Blorp", inRow: true), Part(role: "AXButton", label: "Back", inRow: true),
        Part(role: "AXTextField", label: "Name", inRow: true),
    ] {
        for app in ["x.y", notes] { #expect(!auto(byRef, Facts(parts: [part]), app: app)) }
    }
    // Other buttons, twice, and everything else at the place.
    #expect(!auto(.click(.ref("e1"), button: .right, count: 1), Facts(parts: [back])))
    #expect(!auto(.click(.ref("e1"), button: .left, count: 2), Facts(parts: [area()])))
    #expect(!auto(byPoint, Facts(parts: [back, Part(role: "AXPopUpButton", label: "Blorp")])))
    // There could be a link in the text.
    #expect(!auto(byPoint, Facts(parts: [area()])))
}

@Test func keysThatAutoStillAsks() throws {
    func auto(_ keys: String, _ part: Part, menu: String? = nil, app: String = "x.y") throws -> Bool {
        PebbleControlTests.auto(.key(try KeyCombo(keys)), Facts(parts: [part], menu: menu), app: app)
    }
    // Arrow keys change these.
    for role in ["AXSlider", "AXRadioButton", "AXPopUpButton", "AXIncrementor", "AXComboBox", "AXTable"] {
        for keys in ["left", "down"] {
            #expect(try !auto(keys, Part(role: role, label: "Blorp")), "\(role)")
            #expect(try !auto(keys, Part(role: role, label: "Blorp"), app: calculator), "\(role)")
        }
    }
    let line = Part(role: "AXTextField", label: "Copies")
    #expect(try auto("left", line) && !auto("down", line) && !auto("shift+left", area()))
    #expect(try !auto("left", Part(role: "AXTextField", label: "a", inRow: true)))
    for app in ["x.y", notes, calculator] {
        #expect(try !auto("escape", area(), app: app) && !auto("cmd+s", area(), menu: "Save", app: app))
        #expect(try !auto("cmd+c", area(), app: app) && !auto("cmd+z", area(), menu: "Undo", app: app))
    }
    let display = Part(role: "AXStaticText", label: "0")
    #expect(try !auto("escape", display, app: calculator) && !auto("space", display, app: calculator))
    let search = Part(role: "AXTextField", label: "Find", isSearch: true)
    for app in ["x.y", notes] { #expect(try !auto("return", search, app: app)) }
}

@Test func typingInAuto() throws {
    let act = Act.type("a", ref: nil)
    for selected in [1, nil] {
        #expect(!auto(act, Facts(parts: [area(selected)]), app: notes))
        for keys in ["e", "return", "space"] {
            #expect(try !auto(.key(KeyCombo(keys)), Facts(parts: [area(selected)]), app: notes), "\(keys)")
        }
    }
    #expect(!auto(act, Facts(parts: [area()])))
    #expect(try !auto(.key(KeyCombo("e")), Facts(parts: [area()])))
    #expect(try !auto(.key(KeyCombo("delete")), Facts(parts: [area()]), app: notes))
}

/// A word or a line at once, though nothing is marked.
@Test func deletingALineAtOnce() throws {
    for keys in ["cmd+delete", "alt+delete", "alt+forwarddelete", "ctrl+k", "ctrl+shift+k"] {
        for app in [notes, "com.apple.TextEdit"] {
            #expect(try key(keys, Facts(parts: [area()]), app: app) == .routine, "\(keys)")
            #expect(try key(keys, Facts(parts: [area(nil)]), app: app) == .sensitive, "\(keys)")
            #expect(try !auto(.key(KeyCombo(keys)), Facts(parts: [area()]), app: app), "\(keys)")
            // The name of a menu entry still counts.
            #expect(try key(keys, Facts(parts: [area()], menu: "Blorp"), app: app) == .sensitive, "\(keys)")
        }
        for app in ["x.y", calculator] {
            #expect(try key(keys, Facts(parts: [area()]), app: app) == .sensitive, "\(keys)")
        }
    }
}
