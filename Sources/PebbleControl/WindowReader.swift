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
}

/// Reads the elements of one window.
struct WindowReader<Node: UINode> {

    let window: CGRect
    let scale: Scale
    private(set) var elements: [Element] = []
    private(set) var seen: [String: Seen<Node>] = [:]
    /// The address of each web page met, nil where it cannot be read.
    private(set) var pages: [URL?] = []
    private var visited = 0
    private let end = ContinuousClock.now + Reading.maxTime

    init(window: CGRect, scale: Scale) {
        self.window = window
        self.scale = scale
    }

    /// Throws when Stop, a timeout or a cancel came meanwhile.
    mutating func read(_ window: Node) throws { try read(window, depth: 0, inPage: false, clip: self.window) }

    private mutating func read(_ node: Node, depth: Int, inPage: Bool, clip: CGRect) throws {
        try Task.checkCancellation()
        guard depth < Reading.maxDepth, visited < Reading.maxVisited, elements.count < Reading.maxElements,
            ContinuousClock.now < end, let found = node.values(Reading.attributes)
        else { return }
        visited += 1
        let role = found[kAXRoleAttribute] as? String ?? ""
        let isPage = role == "AXWebArea"
        if isPage { pages.append(Self.address(node)) }
        // Without a subrole that can be trusted no value is read.
        let secure = Reading.isSecure(role: role, subrole: found[kAXSubroleAttribute] as? String)
        let frame = Node.frame(found)
        var clip = clip
        if depth > 0, let frame {
            // What lies fully outside cannot be seen, and neither can its content.
            // Boxes without a size are only looked through.
            let shown = frame.intersection(clip)
            if let place = scale.pixels(shown, in: window) {
                add(node, role: role, found, secure: secure, inPage: inPage || isPage, frame, shown, place)
                if role == "AXScrollArea" { clip = shown }
            } else if frame.width >= 1, frame.height >= 1 {
                return
            }
        }
        if !secure { try readChildren(found, depth: depth, inPage: inPage || isPage, clip: clip) }
    }

    private mutating func readChildren(_ found: [String: Any], depth: Int, inPage: Bool, clip: CGRect) throws {
        for child in (found[kAXChildrenAttribute] as? [Node] ?? []) {
            try read(child, depth: depth + 1, inPage: inPage, clip: clip)
        }
    }

    private mutating func add(
        _ node: Node, role: String, _ found: [String: Any], secure: Bool, inPage: Bool, _ frame: CGRect, _ shown: CGRect,
        _ place: (x: Int, y: Int, w: Int, h: Int)
    ) {
        let name = Reading.name(node, role: role, found)
        if name.isEmpty, Reading.boxes.contains(role) { return }
        let ref = "e\(elements.count + 1)"
        elements.append(
            Element(
                ref: ref, role: secure ? "password" : Reading.plain(role), name: name,
                value: secure ? nil : Reading.text(node.value(kAXValueAttribute)),
                x: place.x, y: place.y, w: place.w, h: place.h))
        seen[ref] = Seen(
            node: node, role: role, name: name, frame: frame.offsetBy(dx: -window.minX, dy: -window.minY),
            shown: shown.offsetBy(dx: -window.minX, dy: -window.minY), secure: secure, inPage: inPage)
    }

    static func address(_ page: Node) -> URL? { page.value(kAXURLAttribute) as? URL }

    /// The pages on top in a window, found without reading their content.
    static func topPages(_ window: Node) -> [URL?] {
        var pages: [URL?] = []
        var level = [window]
        var visited = 0
        for _ in 0..<Reading.maxDepth where !level.isEmpty {
            var next: [Node] = []
            for node in level {
                visited += 1
                guard visited < 500, let found = node.values([kAXRoleAttribute, kAXChildrenAttribute]) else { continue }
                if found[kAXRoleAttribute] as? String == "AXWebArea" {
                    pages.append(address(node))
                } else {
                    next += (found[kAXChildrenAttribute] as? [Node] ?? [])
                }
            }
            level = next
        }
        return pages
    }
}

/// Limits, and how single elements are read.
enum Reading {
    static let maxElements = 400
    static let maxVisited = 4000
    static let maxDepth = 60
    static let maxTime = Duration.seconds(5)
    static let maxText = 300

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

    static func isSecure(role: String, subrole: String?) -> Bool {
        role == "AXSecureTextField" || subrole == kAXSecureTextFieldSubrole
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
