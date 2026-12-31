import ApplicationServices
import PebbleProtocol

/// What an element was when it was looked at, to notice when it changed.
struct Seen<Node: UINode>: Sendable {
    let node: Node
    let role: String
    let name: String
    /// Relative to the window, in points: moving the window changes nothing.
    let frame: CGRect
    /// The part that shows, relative to the window: a list may be longer than its scroll area.
    let shown: CGRect
    let secure: Bool
    let inPage: Bool
    let inDialog: Bool
    /// In a row of a list.
    let inRow: Bool
}

/// What is around an element.
struct Surroundings {
    var page = false
    var dialog = false
    var row = false
}

/// Reads the elements of one window.
struct WindowReader<Node: UINode> {

    let window: CGRect
    let scale: Scale
    private(set) var elements: [Element] = []
    private(set) var seen: [String: Seen<Node>] = [:]
    /// Whether something was left out: a limit was reached, or a part did not answer.
    private(set) var more = false
    /// The web pages met on the way. The search has to know them all.
    private(set) var pages: [Node] = []
    private var visited = 0
    private let end = ContinuousClock.now + Reading.maxTime

    init(window: CGRect, scale: Scale) {
        self.window = window
        self.scale = scale
    }

    /// Throws when Stop, a timeout or a cancel came meanwhile.
    mutating func read(_ window: Node) throws {
        try read(window, depth: 0, Surroundings(), clip: self.window)
    }

    private mutating func read(_ node: Node, depth: Int, _ around: Surroundings, clip: CGRect) throws {
        try Task.checkCancellation()
        guard depth < Reading.maxDepth, visited < Reading.maxVisited, elements.count < Reading.maxElements,
            ContinuousClock.now < end
        else {
            more = true
            return
        }
        guard let found = node.values(Reading.attributes) else {
            more = true
            return
        }
        visited += 1
        let role = found[kAXRoleAttribute] as? String ?? ""
        let isPage = role == Reading.pageRole
        if isPage { pages.append(node) }
        var around = around
        around.page = around.page || isPage
        around.dialog = around.dialog || Reading.isDialog(found)
        around.row = around.row || role == kAXRowRole
        let secure = Reading.isSecure(found)
        let frame = Node.frame(found)
        var clip = clip
        if depth > 0, let frame {
            // What lies fully outside cannot be seen, and neither can its content.
            // Boxes without a size are only looked through.
            let shown = frame.intersection(clip)
            if let place = scale.pixels(shown, in: window) {
                add(
                    node, role: role, found, secure: secure, around, frame, shown, place)
                if role == "AXScrollArea" { clip = shown }
            } else if frame.width >= 1, frame.height >= 1 {
                return
            }
        }
        if !Reading.hidesValue(found) { try readChildren(found, depth: depth, around, clip: clip) }
    }

    private mutating func readChildren(_ found: [String: Any], depth: Int, _ around: Surroundings, clip: CGRect)
        throws
    {
        if found[kAXChildrenAttribute] is Unreadable { more = true }
        for child in found[kAXChildrenAttribute] as? [Node] ?? [] {
            try read(child, depth: depth + 1, around, clip: clip)
        }
    }

    private mutating func add(
        _ node: Node, role: String, _ found: [String: Any], secure: Bool, _ around: Surroundings, _ frame: CGRect,
        _ shown: CGRect,
        _ place: (x: Int, y: Int, w: Int, h: Int)
    ) {
        let name = Reading.name(node, role: role, found)
        if name.isEmpty, Reading.boxes.contains(role) { return }
        let ref = "e\(elements.count + 1)"
        elements.append(
            Element(
                ref: ref, role: secure ? "password" : Reading.plain(role), name: name,
                value: Reading.hidesValue(found) ? nil : Reading.text(node.value(kAXValueAttribute)),
                x: place.x, y: place.y, w: place.w, h: place.h))
        seen[ref] = Seen(
            node: node, role: role, name: name, frame: frame.offsetBy(dx: -window.minX, dy: -window.minY),
            shown: shown.offsetBy(dx: -window.minX, dy: -window.minY), secure: secure, inPage: around.page,
            inDialog: around.dialog, inRow: around.row)
    }
}

/// Limits, and how single elements are read.
enum Reading {
    static let maxElements = 400
    static let maxVisited = 4000
    /// Nodes looked at when searching for web pages.
    static let maxSearched = 10_000
    static let maxDepth = 60
    static let maxTime = Duration.seconds(5)
    static let maxText = 300

    static let pageRole = "AXWebArea"
    static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
    ]
    /// Boxes that only hold others. Listed when they have a name.
    static let boxes: Set<String> = [
        "AXGroup", "AXScrollArea", "AXSplitGroup", "AXLayoutArea", "AXLayoutItem", "AXUnknown", "AXRow",
        "AXCell", "AXColumn", "AXList", "AXTable", "AXOutline", "AXSplitter", "AXScrollBar", "AXWebArea",
        "AXToolbar", "AXTabGroup", "AXGenericElement", "AXWindow", "AXSection",
    ]
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    /// Whether it is a password field. An element that does not say what it is
    /// counts as one, except a clear button whose subrole cannot be read.
    static func isSecure(_ found: [String: Any]) -> Bool {
        !isUnclearButton(found) && mayBeSecure(found)
    }

    /// Whether the value, and what is inside, is off limits. Also for those
    /// buttons: an app could call its password field a button.
    static func hidesValue(_ found: [String: Any]) -> Bool { mayBeSecure(found) }

    private static func isUnclearButton(_ found: [String: Any]) -> Bool {
        found[kAXRoleAttribute] as? String == kAXButtonRole && found[kAXSubroleAttribute] is Unreadable
    }

    private static func mayBeSecure(_ found: [String: Any]) -> Bool {
        guard let role = found[kAXRoleAttribute] as? String else { return true }
        guard let subrole = found[kAXSubroleAttribute] else { return role == "AXSecureTextField" }
        return role == "AXSecureTextField" || subrole as? String == nil
            || subrole as? String == kAXSecureTextFieldSubrole
    }

    /// Sheets and dialogs, those of web pages too.
    static func isDialog(_ found: [String: Any]) -> Bool {
        let dialogs: Set<String> = [
            kAXDialogSubrole, kAXSystemDialogSubrole, "AXApplicationDialog", "AXApplicationAlertDialog",
            "AXApplicationAlert",
        ]
        return found[kAXRoleAttribute] as? String == kAXSheetRole
            || (found[kAXSubroleAttribute] as? String).map(dialogs.contains) == true
    }

    static func isSecure(_ node: some UINode) -> Bool {
        node.values([kAXRoleAttribute, kAXSubroleAttribute]).map(isSecure) ?? true
    }

    static func hidesValue(_ node: some UINode) -> Bool {
        node.values([kAXRoleAttribute, kAXSubroleAttribute]).map(hidesValue) ?? true
    }

    /// The label of an element. Never taken from the value of a field.
    static func name(_ node: some UINode, role: String, _ found: [String: Any]) -> String {
        for key in [kAXTitleAttribute, kAXDescriptionAttribute] {
            if let text = text(found[key]) { return text }
        }
        if boxes.contains(role) || role == "AXStaticText" { return "" }
        if let label = node.node(kAXTitleUIElementAttribute), label.role == "AXStaticText",
            let text = text(label.value(kAXValueAttribute))
        {
            return text
        }
        return text(node.value(kAXPlaceholderValueAttribute))
            ?? (role == kAXButtonRole ? text(node.value(kAXRoleDescriptionAttribute)) : nil)
            ?? text(node.value(kAXHelpAttribute)) ?? ""
    }

    static func name(_ node: some UINode, role: String) -> String {
        name(node, role: role, node.values([kAXTitleAttribute, kAXDescriptionAttribute]) ?? [:])
    }

    /// Things that a click presses.
    static let pressRoles: Set<String> = ["AXButton", "AXLink", "AXMenuItem", "AXMenuButton"]

    /// The name, or for plain text and things without a name what they show.
    /// Not for text fields: what is typed there is not a label.
    static func label(_ node: some UINode, role: String) -> String {
        let name = name(node, role: role)
        if !name.isEmpty || textRoles.contains(role) || hidesValue(node) { return name }
        return text(node.value(kAXValueAttribute)) ?? ""
    }

    /// How many characters typing would replace; nil if it cannot be told.
    /// `focusFirst`: the field does not have the keyboard yet. Giving it to a
    /// field of one line often marks all of it.
    static func selected(_ node: some UINode, role: String, focusFirst: Bool) -> Int? {
        if role == "AXTextArea" || !focusFirst,
            let range = node.value(kAXSelectedTextRangeAttribute) as? CFRange, range.length >= 0
        {
            return range.length
        }
        // More than there is cannot be marked.
        return (node.value(kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue
            ?? (node.value(kAXValueAttribute) as? String)?.utf16.count
    }

    /// Text and numbers, cut to a readable length; nil if there is none.
    static func text(_ value: Any?) -> String? {
        let text: String
        switch value {
        case let string as String: text = string
        case let number as NSNumber: text = number.stringValue
        default: return nil
        }
        if text.isEmpty { return nil }
        return text.count > maxText ? text.prefix(maxText) + "…" : text
    }

    static func plain(_ role: String) -> String {
        (role.hasPrefix("AX") ? String(role.dropFirst(2)) : role).lowercased()
    }
}
