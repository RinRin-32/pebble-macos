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
        /// In a row of a list.
        var inRow = false
        var isTab = false
        /// A search field.
        var isSearch = false
        /// How many characters typing would replace; nil if it cannot be told.
        var selected: Int? = 0
    }

    /// Title of the window.
    var window = ""
    /// What is clicked, or has the keyboard. Empty: it cannot be told.
    var parts: [Part] = []
    /// The window is a dialog, or shows one.
    var dialog = false
    /// The buttons in dialogs, without those of the title bar; nil if the window could not be read completely.
    var dialogButtons: [String]? = []
    /// The window shows web pages.
    var pages = false
    /// Typed text goes out as keys, not straight into the field.
    var asKeys = false
    /// The menu entry of a shortcut.
    var menu: String?
    /// The button that return presses.
    var defaultButton: String?
}

struct Judgement: Equatable, Sendable {
    var level: Level
    /// Harmless enough for a chat on Auto; less than routine.
    var auto = false
    /// What will happen, in our words: `Click “Send”`.
    var summary: String
    /// Text that will be typed.
    var text: String?
}

/// Works out the level of an act. No macOS calls in here. Routine is only what
/// is known to be harmless; everything else is sensitive, see docs/APPROVALS.md.
enum Judge {
    /// Apps where return in a text area is a new line. Messengers send on it.
    static let editors: Set<String> = ["com.apple.notes", "com.apple.textedit"]
    /// Names that are not known do no harm in there.
    static let harmless: Set<String> = ["com.apple.calculator"]

    /// More marked characters than this are a loss.
    static let few = 10

    static func judge(_ act: Act, _ facts: Facts, app: String) -> Judgement {
        let app = app.lowercased()
        var judgement = level(act, facts, app)
        judgement.auto = judgement.level == .routine && auto(act, facts, app)
        return judgement
    }

    private static func level(_ act: Act, _ facts: Facts, _ app: String) -> Judgement {
        switch act {
        case .click(_, let button, let count):
            let verb = button == .right ? "Right-click" : count > 1 ? "Double-click" : "Click"
            // A right click only opens a menu.
            let level = button == .right ? .routine : click(facts, count: count, app)
            return Judgement(level: level, summary: "\(verb) \(name(facts.parts.first))")
        case .type(let text, _):
            let field = facts.parts.first
            if field?.secure == true {
                return Judgement(level: .sensitive, summary: "Type a password into \(name(field))")
            }
            return Judgement(level: type(text, facts, app), summary: "Type into \(name(field))", text: text)
        case .key(let combo):
            let menu = facts.menu.map { " (\(quoted($0)))" } ?? ""
            let place = facts.menu == nil && combo.modifiers.isEmpty ? " in \(name(facts.parts.first))" : ""
            return Judgement(level: key(combo, facts, app), summary: "Press \(combo.text)\(menu)\(place)")
        case .scroll(_, let direction, _):
            return Judgement(level: .routine, summary: "Scroll \(direction.rawValue)")
        }
    }

    // MARK: Kinds of acts

    private static func click(_ facts: Facts, count: Int, _ app: String) -> Level {
        guard let first = facts.parts.first else { return .sensitive }
        // A double click opens things, except in text, where it marks a word.
        // In the Finder a name is text as well.
        if count > 1, !harmless.contains(app), !isText(first) || app == "com.apple.finder" { return .sensitive }
        return facts.parts.map { press($0, facts, app) }.max() ?? .sensitive
    }

    /// Pressing one element.
    private static func press(_ part: Facts.Part, _ facts: Facts, _ app: String) -> Level {
        // A click into a text field only moves the cursor.
        if isText(part) { return .routine }
        if Words.isWayOut(part.label), pressable.contains(part.role) {
            // Next to another button Close may lose something, such as next to Keep Editing.
            let others = facts.dialogButtons?.contains { !Words.isClose($0) && !Words.isHelp($0) } ?? true
            return part.inDialog && Words.isClose(part.label) && others ? .sensitive : .routine
        }
        // There it moves, renames or deletes files.
        if app == "com.apple.finder", Words.isUndo(part.label) { return .sensitive }
        if Words.isSensitive(part.label) || app == "com.apple.finder" && Words.opens(part.label) { return .sensitive }
        // Any other button in a dialog may be the one that confirms.
        if part.inDialog { return .sensitive }
        if harmless.contains(app), !part.label.isEmpty { return .routine }
        if part.isTab && !part.inPage || Words.isHarmless(part.label) && pressable.contains(part.role) {
            return .routine
        }
        // A web page gives any role to anything; an app of the Mac does not.
        if part.inPage { return .sensitive }
        return opening.contains(part.role) || part.inRow && selecting.contains(part.role) && !part.label.isEmpty
            ? .routine : .sensitive
    }

    private static func type(_ text: String, _ facts: Facts, _ app: String) -> Level {
        guard let field = facts.parts.first, !loses(field) else { return .sensitive }
        if text.contains(where: \.isNewline) {
            // Put into a text area it is text. As a key, or in one line, it may send.
            return isArea(field) && (!facts.asKeys || editors.contains(app)) ? .routine : .sensitive
        }
        // Letters outside a text field are shortcuts, and space presses a button.
        return isText(field) || harmless.contains(app) ? .routine : .sensitive
    }

    private static func key(_ combo: KeyCombo, _ facts: Facts, _ app: String) -> Level {
        let field = facts.parts.first
        let finder = app == "com.apple.finder"
        if let menu = facts.menu {
            // In an editor undo only takes back what was written.
            let known = Words.isSensitiveEntry(menu) && !(editors.contains(app) && Words.takesBack(menu))
            if known || finder && (Words.opens(menu) || Words.isUndo(menu)) { return .sensitive }
        }
        let shortcut = !combo.modifiers.isDisjoint(with: [.command, .control, .option])
        let writing = field.map(isText) ?? false
        let changing = writing && field.map(loses) == false
        let calm = harmless.contains(app) && !facts.dialog
        switch combo.key {
        case "return":
            if shortcut { return .sensitive }
            if calm || field.map(isArea) == true && editors.contains(app) && changing { return .routine }
            // The button gets it only if nothing else takes the key: a text
            // field may send, and a web page does what it likes.
            let isFree = field.map { !writing && !$0.inPage } ?? !facts.pages
            if isFree, let button = facts.defaultButton {
                return press(.init(role: "AXButton", label: button, inDialog: facts.dialog), facts, app)
            }
            return field?.isSearch == true && !facts.dialog ? .routine : .sensitive
        case "space" where !shortcut:
            if writing { return changing ? .routine : .sensitive }
            return field.map { press($0, facts, app) } ?? .sensitive
        case _ where !shortcut && ["delete", "forwarddelete"].contains(combo.key):
            return changing || calm ? .routine : .sensitive
        // In a text area it is a character.
        case "tab" where !shortcut && field.map(isArea) == true: return changing ? .routine : .sensitive
        default: break
        }
        if !shortcut {
            if KeyCombo.named[combo.key] != nil { return moving.contains(combo.key) ? .routine : .sensitive }
            return changing || calm && !writing ? .routine : .sensitive
        }
        // These open what is selected, and undo moves and deletes files.
        if finder, combo.modifiers.contains(.command), ["o", "down", "z"].contains(combo.key) { return .sensitive }
        // An app can put anything on a usual shortcut, so its name decides.
        if let menu = facts.menu {
            return Words.isHarmlessEntry(menu) || changing && Words.cuts(menu) ? .routine : .sensitive
        }
        let main = combo.modifiers.subtracting(.shift)
        // A word or a line at once.
        if ["delete", "forwarddelete"].contains(combo.key) || main == .control && combo.key == "k" {
            return changing && editors.contains(app) ? .routine : .sensitive
        }
        if main == .command {
            let marks = writing && marking.contains(combo.key) || changing && combo.key == "x"
            return editing.contains(combo.key) || marks ? .routine : .sensitive
        }
        if main == .control { return combo.key == "tab" || changing && !combo.isNamed ? .routine : .sensitive }
        return main == .option && writing && moving.contains(combo.key) ? .routine : .sensitive
    }

    /// Keys that only move or leave.
    private static let moving: Set<String> = [
        "escape", "tab", "left", "right", "up", "down", "home", "end", "pageup", "pagedown",
    ]
    /// With command: copy, find, undo, new, save, close, size. Not paste: what
    /// the clipboard holds is not known here.
    private static let editing: Set<String> = [
        "a", "c", "f", "g", "z", "n", "t", "s", "w", "+", "-", "=", "0", "left", "right", "up", "down",
    ]
    /// With command, in text.
    private static let marking: Set<String> = ["b", "i", "u"]

    // MARK: Auto

    /// Whether a routine act may run in a chat on Auto without asking: only
    /// what is listed here. What an app or page can put behind a harmless name
    /// or role stays out.
    private static func auto(_ act: Act, _ facts: Facts, _ app: String) -> Bool {
        if case .scroll = act { return true }
        guard !facts.pages, !facts.dialog, facts.parts.allSatisfy({ !$0.inPage && !$0.inDialog && !$0.secure })
        else { return false }
        let field = facts.parts.first
        let calm = harmless.contains(app)
        switch act {
        case .click(let place, .left, 1):
            // At a point in a text there could be a link.
            let byRef = if case .ref = place { true } else { false }
            return field != nil
                && facts.parts.allSatisfy { part in
                    guard !part.inRow else { return false }
                    if isText(part) { return byRef && isPlainField(part) }
                    return part.isTab || part.role == "AXButton" && (calm || Words.isAuto(part.label))
                }
        case .click, .scroll: return false
        case .type: return field.map { isEditor($0, app) || calm && !isText($0) } ?? false
        case .key(let combo):
            if let menu = facts.menu { return Words.isAuto(menu) }
            guard let field, combo.modifiers.isSubset(of: .shift) else { return false }
            if calm, !isText(field) { return ["return", "delete"].contains(combo.key) || !combo.isNamed }
            if moving.contains(combo.key) {
                // Up and down can change a number or pick a suggestion in a field of one line.
                let moves =
                    ["left", "right", "home", "end"].contains(combo.key)
                    || isArea(field) && ["up", "down", "pageup", "pagedown"].contains(combo.key)
                return moves && combo.modifiers.isEmpty && isPlainField(field)
            }
            let writes = !combo.isNamed || combo.key == "space" || combo.key == "return" && isArea(field)
            return writes && isEditor(field, app)
        }
    }

    /// Not one that opens a list, and not the name of something in a list.
    private static func isPlainField(_ part: Facts.Part) -> Bool {
        isText(part) && part.role != "AXComboBox" && !part.inRow
    }
    /// A text of Notes or TextEdit in which typing replaces nothing.
    private static func isEditor(_ part: Facts.Part, _ app: String) -> Bool {
        editors.contains(app) && isPlainField(part) && part.selected == 0
    }

    // MARK: Roles and names

    /// A harmless name counts only on these, not on boxes and pictures.
    static let pressable: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton",
        "AXDisclosureTriangle", "AXStaticText", "AXMenuBarItem",
    ]
    /// These only open or show something.
    private static let opening: Set<String> = [
        "AXDisclosureTriangle", "AXPopUpButton", "AXMenuButton", "AXMenuBarItem", "AXScrollBar", "AXRow",
    ]
    /// In a row of a list a click on these selects the row, if they have a
    /// name. Not pictures: they are often buttons.
    private static let selecting: Set<String> = ["AXStaticText", "AXCell"]

    /// Whether a change would replace more than a few characters.
    private static func loses(_ part: Facts.Part) -> Bool { isText(part) && (part.selected ?? .max) > few }
    static func isText(_ part: Facts.Part) -> Bool { Reading.textRoles.contains(part.role) && !part.secure }
    /// A text area of the Mac, not of a web page.
    private static func isArea(_ part: Facts.Part) -> Bool { part.role == "AXTextArea" && !part.inPage && !part.secure }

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
    /// Beginnings of words: `delet` is delete, deletes and deleting.
    private static let stems = [
        // Sending and sharing
        "send", "resend", "submit", "post", "repost", "publish", "shar", "tweet", "retweet", "upload", "invit",
        "forward", "airdrop", "paperplane", "apply",
        // Money
        "purchas", "order", "checkout", "subscri", "donat", "transfer", "withdraw", "reserv", "trade", "trading",
        "payment", "proceed", "redeem", "renew", "upgrad", "trial",
        // Losing something
        "delet", "remov", "eras", "trash", "discard", "destroy", "reset", "empty", "uninstall", "replac",
        "overwrit", "unsubscri", "leav", "revert",
        // Accounts and rights
        "login", "logout", "regist", "authori", "allow", "approv", "grant", "accept", "agree", "consent",
        "confirm", "install", "enabl", "disabl", "deactivat", "activat", "password", "unlock", "merg", "deploy",
        "execut",
        // The Mac and its disks
        "eject", "restart",
        // Mail and people
        "archiv",
        // The clipboard may hold anything.
        "paste", "pasting",
    ]
    /// Whole words, or several.
    private static let words = [
        "pay", "pays", "paying", "buy", "buying", "sell", "bid", "book", "booking", "get", "bin", "call", "dial",
        "join", "run", "yes", "ok", "okay", "sign in", "sign up", "sign out", "sign here", "sign and",
        "sign document", "log in", "log out", "check out", "reply all", "clear all", "clear history", "don t save",
        "shut down", "shutdown", "log off", "quit", "sleep", "forget", "block", "blocking", "junk",
        "mark as spam", "move to spam", "report spam", "cancel subscription", "cancel order", "create account",
        "turn off", "turn on",
    ]
    private static let japanese = [
        "送信", "送る", "送付", "転送", "返信", "投稿", "ポスト", "公開", "共有", "シェア", "ツイート", "アップロード", "招待",
        "発信", "通話", "参加", "申請", "応募",
        "購入", "買う", "買い", "注文", "支払", "決済", "課金", "予約", "申し込", "申込", "寄付", "振込", "振り込", "送金", "売却",
        "削除", "消去", "消す", "捨て", "ゴミ箱", "ごみ箱", "破棄", "初期化", "リセット", "保存しない", "置き換え", "上書き",
        "退会", "解約", "解除",
        "ログイン", "サインイン", "ログアウト", "サインアウト", "登録", "署名", "許可", "承認", "同意", "承諾", "確認", "確定",
        "取り出す", "取り出し", "終了", "シャットダウン", "再起動", "アーカイブ", "ブロック", "迷惑メール",
        "スパムに", "スパムとして",
        "実行", "インストール", "有効に", "無効に", "パスワード", "はい", "okする", "ペースト", "貼り付け",
    ]
    /// Exactly these leave a dialog without doing anything.
    private static let wayOut: Set<String> = [
        "cancel", "close", "not now", "later", "back", "dismiss", "don t allow", "close button",
        "キャンセル", "閉じる", "戻る", "後で", "今はしない", "許可しない", "クローズボタン",
    ]
    /// Exactly these only show something else, or start something new and empty.
    private static let harmless: Set<String> = [
        "go back", "previous", "previous page", "next page", "first page", "last page", "search", "find",
        "clear search", "filter", "sort", "zoom", "zoom in", "zoom out", "zoom button", "actual size", "expand",
        "expand all", "collapse", "collapse all", "more", "show more", "show less", "see more", "see less",
        "read more", "load more", "show sidebar", "hide sidebar", "toggle sidebar", "sidebar", "menu", "home",
        "scroll up", "scroll down", "page up", "page down", "increment page button", "decrement page button",
        "increment arrow button", "decrement arrow button", "minimize", "minimize button", "full screen button",
        "enter full screen", "exit full screen", "reload", "refresh", "today", "day", "week", "month", "year",
        "bold", "italic", "underline", "undo", "redo", "copy", "select all", "find next", "find previous",
        "compose", "new", "new note", "new message", "new document", "new folder", "new window", "new tab",
        "前へ", "前のページ", "次のページ", "最初のページ", "最後のページ", "検索", "絞り込み", "並べ替え", "拡大", "縮小",
        "展開", "折りたたむ", "もっと見る", "さらに表示", "サイドバーを表示", "サイドバーを隠す", "サイドバー", "メニュー", "ホーム",
        "再読み込み", "今日", "日", "週", "月", "年", "太字", "斜体", "下線", "コピー", "すべてを選択", "取り消す", "やり直す",
        "新規", "新規メモ", "新規メッセージ", "新規書類", "新規フォルダ", "新規ウインドウ", "新規タブ", "しまうボタン",
        "フルスクリーンボタン",
    ]

    static func isSensitive(_ label: String) -> Bool {
        let label = plain(label)
        return label == "sign" || label.split(separator: " ").contains { word in stems.contains(where: word.hasPrefix) }
            || words.contains { " \(label) ".contains(" \($0) ") } || japanese.contains { label.contains($0) }
    }

    static func isWayOut(_ label: String) -> Bool { wayOut.contains(plain(label)) }
    static func isHarmless(_ label: String) -> Bool { harmless.contains(plain(label)) || isWayOut(label) }

    /// Menu entries that are harmless, besides those that are as buttons.
    private static let entries: Set<String> = [
        "save", "close window", "close tab", "bigger", "smaller", "make text bigger", "make text smaller",
        "show fonts", "hide fonts", "use selection for find", "jump to selection", "new finder window",
        "new viewer window",
        "ボールド", "イタリック", "アンダーライン", "フォントパネルを表示", "フォントパネルを隠す", "実際のサイズ",
        "保存", "ウインドウを閉じる", "タブを閉じる", "次を検索", "前を検索", "大きく", "小さく", "選択部分を検索に使用",
    ]

    /// "取り消す" is undo in a menu, but holds the word for erasing. On a button
    /// it may cancel an order, so there it stays sensitive.
    static func isSensitiveEntry(_ title: String) -> Bool {
        let (words, undo) = (plain(title), "取り消す")
        return isSensitive(words.hasPrefix(undo) ? String(words.dropFirst(undo.count)) : words)
    }

    /// "Undo Typing" says what it takes back.
    static func isHarmlessEntry(_ title: String) -> Bool {
        let words = plain(title)
        return isHarmless(title) || entries.contains(words) || isUndo(title)
    }

    static func isUndo(_ title: String) -> Bool { takesBack(title) || begins(title, with: ["redo", "やり直す"]) }
    static func takesBack(_ title: String) -> Bool { begins(title, with: ["undo", "取り消す"]) }

    private static func begins(_ title: String, with words: [String]) -> Bool {
        let title = plain(title)
        return words.contains { title == $0 || title.hasPrefix($0 + " ") }
    }

    /// Closing, which may come with a question of its own.
    static func isClose(_ label: String) -> Bool {
        ["close", "close button", "閉じる", "クローズボタン"].contains(plain(label))
    }

    static func isHelp(_ label: String) -> Bool {
        ["help", "help button", "ヘルプ", "ヘルプボタン"].contains(plain(label))
    }

    /// Harmless enough for a chat on Auto: back, search and zoom.
    static func isAuto(_ label: String) -> Bool {
        [
            "back", "go back", "search", "find", "zoom", "zoom in", "zoom out", "actual size",
            "戻る", "検索", "拡大", "縮小", "実際のサイズ",
        ].contains(plain(label))
    }

    /// Cutting takes away what is selected, so only in text.
    static func cuts(_ title: String) -> Bool { ["cut", "カット"].contains(plain(title)) }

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
    var isNamed: Bool { Self.named[key] != nil }

    /// As pebble writes it: `cmd+shift+d`.
    var text: String {
        let names: [(Modifiers, String)] = [
            (.command, "cmd"), (.control, "ctrl"), (.option, "alt"), (.shift, "shift"),
        ]
        return (names.filter { modifiers.contains($0.0) }.map(\.1) + [key]).joined(separator: "+")
    }
}
