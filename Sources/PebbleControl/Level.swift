import Foundation

/// How much say the person has in an action, see docs/APPROVALS.md. What is
/// blocked never gets here.
enum Level: String, Comparable, Sendable {
    case routine, sensitive
    static func < (a: Level, b: Level) -> Bool { a == .routine && b == .sensitive }
}

/// What an act would touch, read from the window just before.
public struct Facts: Equatable, Sendable {
    public struct Part: Equatable, Sendable {
        var role: String
        /// Its name, or its text if it has no name.
        var label: String
        var secure = false
        var inPage = false
        var inDialog = false
    }

    /// Title of the window.
    var window = ""
    /// What is clicked, or has the keyboard. Empty: it cannot be told.
    var parts: [Part] = []
    /// The window is a dialog, or shows one.
    var dialog = false
    /// The window shows web pages.
    var pages = false
    /// The menu entry of a shortcut.
    var menu: String?
    /// The button that return presses.
    var defaultButton: String?
}

struct Judgement: Equatable, Sendable {
    var level: Level
    /// What will happen, in our words: `Click “Send”`.
    var summary: String
    /// Text that will be typed.
    var text: String?
}

/// Works out the level of an act. No macOS calls in here. A label can lie, and
/// not all languages are known: what cannot be placed is sensitive.
enum Judge {
    static func judge(_ act: Act, _ facts: Facts, app: String) -> Judgement {
        let finder = app.lowercased() == "com.apple.finder"
        switch act {
        case .click(_, let button, let count):
            let verb = button == .right ? "Right-click" : count > 1 ? "Double-click" : "Click"
            // A right click only opens a menu.
            let opens = finder && count > 1
            let level: Level = button == .right ? .routine : opens ? .sensitive : click(facts, finder: finder)
            return Judgement(level: level, summary: "\(verb) \(name(facts.parts.first))")
        case .type(let text, _):
            let field = facts.parts.first
            if field?.secure == true {
                return Judgement(level: .sensitive, summary: "Type a password into \(name(field))")
            }
            return Judgement(level: type(text, facts), summary: "Type into \(name(field))", text: text)
        case .key(let combo):
            let menu = facts.menu.map { " (\(quoted($0)))" } ?? ""
            let place = facts.menu == nil && combo.modifiers.isEmpty ? " in \(name(facts.parts.first))" : ""
            return Judgement(level: key(combo, facts, finder: finder), summary: "Press \(combo.text)\(menu)\(place)")
        case .scroll(_, let direction, _):
            return Judgement(level: .routine, summary: "Scroll \(direction.rawValue)")
        }
    }

    // MARK: Kinds of acts

    private static func click(_ facts: Facts, finder: Bool) -> Level {
        guard let first = facts.parts.first, !unplaced.contains(first.role) else { return .sensitive }
        return facts.parts.map { press($0, finder: finder) }.max() ?? .sensitive
    }

    /// Pressing one element.
    private static func press(_ part: Facts.Part, finder: Bool) -> Level {
        // A click into a text field only moves the cursor.
        if Words.isWayOut(part.label) || Reading.textRoles.contains(part.role) { return .routine }
        if Words.isSensitive(part.label) || finder && Words.opens(part.label) { return .sensitive }
        // Every other button in a dialog may be the one that confirms.
        if buttons.contains(part.role) { return part.inDialog || part.label.isEmpty ? .sensitive : .routine }
        return .routine
    }

    private static func type(_ text: String, _ facts: Facts) -> Level {
        guard let field = facts.parts.first else { return .sensitive }
        // Only a text area of the Mac takes a new line as text. Elsewhere it
        // is the return key, and sends the message or form.
        if text.contains(where: \.isNewline), field.role != "AXTextArea" || field.inPage { return .sensitive }
        if isText(field) { return .routine }
        // Letters outside a text field are shortcuts, and space presses a button.
        return field.inPage || facts.pages || facts.dialog || text.contains(where: \.isWhitespace)
            ? .sensitive : .routine
    }

    private static func key(_ combo: KeyCombo, _ facts: Facts, finder: Bool) -> Level {
        let field = facts.parts.first
        if let menu = facts.menu, Words.isSensitive(menu) || finder && Words.opens(menu) { return .sensitive }
        let shortcut = !combo.modifiers.isDisjoint(with: [.command, .control, .option])
        let writing = field.map { isText($0) && !$0.secure } ?? false
        switch combo.key {
        case "return":
            if shortcut { return .sensitive }
            if writing, field?.role == "AXTextArea", field?.inPage == false { return .routine }
            if let button = facts.defaultButton {
                return press(.init(role: "AXButton", label: button, inDialog: facts.dialog), finder: finder)
            }
            // With nothing in focus this could still be a web page.
            return facts.dialog || facts.pages || field.map { $0.role != "AXSearchField" } ?? false
                ? .sensitive : .routine
        case "space" where !shortcut:
            if writing { return .routine }
            guard let field else { return facts.dialog || facts.pages ? .sensitive : .routine }
            return press(field, finder: finder)
        case "delete", "forwarddelete": return writing ? .routine : .sensitive
        // Outside a text field this can take away what is selected.
        case "x" where combo.modifiers.contains(.command): return writing ? .routine : .sensitive
        // What the clipboard holds is not known here.
        case "v" where combo.modifiers.contains(.command): return .sensitive
        case "o" where finder && combo.modifiers.contains(.command): return .sensitive
        case "down" where finder && combo.modifiers.contains(.command): return .sensitive
        default:
            if shortcut || KeyCombo.named[combo.key] != nil || writing { return .routine }
            return field?.inPage == true || facts.pages || facts.dialog ? .sensitive : .routine
        }
    }

    // MARK: Roles and names

    private static let buttons: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton",
    ]
    /// Boxes. A click on one lands on something the app does not describe.
    private static let unplaced = Reading.boxes.subtracting(["AXRow", "AXCell", "AXScrollBar", "AXSplitter"])

    private static func isText(_ part: Facts.Part) -> Bool { Reading.textRoles.contains(part.role) && !part.secure }

    private static func name(_ part: Facts.Part?) -> String {
        guard let part else { return "a place that cannot be described" }
        return part.label.isEmpty ? "something without a name (\(Reading.plain(part.role)))" : quoted(part.label)
    }

    /// In one line, cut, and without quotes of its own: a label must not be
    /// able to look like the words around it.
    static func quoted(_ label: String) -> String {
        let hidden: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator]
        let line = String(
            String.UnicodeScalarView(
                label.unicodeScalars.map {
                    hidden.contains($0.properties.generalCategory) ? " " : "“”\"".unicodeScalars.contains($0) ? "'" : $0
                }))
        return "“\(line.count > 80 ? line.prefix(80) + "…" : line)”"
    }
}

/// Words on buttons and menu entries, in English and Japanese.
enum Words {
    private static let english = [
        // Sending and sharing
        "send", "submit", "post", "publish", "share", "tweet", "upload", "invite", "call", "dial", "join",
        "airdrop", "paperplane",
        // Money
        "buy", "purchase", "order", "pay", "checkout", "check out", "subscribe", "donate", "transfer",
        "withdraw", "bid", "book", "reserve", "trade", "sell",
        // Losing something
        "delete", "remove", "erase", "trash", "discard", "destroy", "reset", "empty", "clear all", "clear history",
        "uninstall", "replace", "overwrite", "don t save", "unsubscribe", "leave", "cancel subscription",
        "cancel order", "revert",
        // Accounts and rights
        "sign in", "sign up", "sign out", "sign here", "sign and", "sign document", "log in", "login", "log out",
        "logout", "register", "create account", "authorize", "authorise",
        "allow", "approve", "grant", "accept", "agree", "consent", "confirm", "install", "enable", "disable",
        "deactivate", "turn off", "turn on", "password", "merge", "deploy", "run", "execute", "yes", "ok",
        // The clipboard may hold anything.
        "paste",
    ]
    private static let japanese = [
        "送信", "投稿", "公開", "共有", "アップロード", "招待", "発信", "通話", "参加",
        "購入", "注文", "支払", "決済", "予約", "申し込", "申込", "寄付", "振込", "送金", "売却",
        "削除", "消去", "ゴミ箱", "ごみ箱", "破棄", "初期化", "リセット", "保存しない", "置き換え", "上書き", "退会", "解約", "解除",
        "ログイン", "サインイン", "ログアウト", "サインアウト", "登録", "署名", "許可", "承認", "同意", "承諾", "確認", "確定",
        "実行", "インストール", "有効に", "無効に", "パスワード", "はい", "ペースト", "貼り付け",
    ]
    /// Exactly these leave a dialog without doing anything.
    private static let wayOut: Set<String> = [
        "cancel", "close", "not now", "later", "back", "dismiss", "don t allow", "close button",
        "キャンセル", "閉じる", "戻る", "後で", "今はしない", "許可しない", "クローズボタン",
    ]

    static func isSensitive(_ label: String) -> Bool {
        let label = plain(label)
        return label == "sign" || english.contains { " \(label) ".contains(" \($0) ") }
            || japanese.contains { label.contains($0) }
    }

    static func isWayOut(_ label: String) -> Bool { wayOut.contains(plain(label)) }

    /// In the Finder this can start any app or script.
    static func opens(_ label: String) -> Bool {
        let label = plain(label)
        return " \(label) ".contains(" open ") || label.contains("開く")
    }

    /// Lower case, full-width letters made plain, one space between words.
    private static func plain(_ label: String) -> String {
        let folded = label.precomposedStringWithCompatibilityMapping.lowercased()
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en"))
            .precomposedStringWithCanonicalMapping
        return folded.split { !$0.isLetter && !$0.isNumber && $0 != "ー" }.joined(separator: " ")
    }
}

extension KeyCombo {
    /// As pebble writes it: `cmd+shift+d`.
    var text: String {
        let names: [(Modifiers, String)] = [
            (.command, "cmd"), (.control, "ctrl"), (.option, "alt"), (.shift, "shift"),
        ]
        return (names.filter { modifiers.contains($0.0) }.map(\.1) + [key]).joined(separator: "+")
    }
}
