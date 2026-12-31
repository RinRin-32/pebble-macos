import ApplicationServices
import PebbleProtocol

/// Looks through a whole window for web pages, and for content of other
/// processes. Whatever it could not look at makes the result incomplete.
struct PageSearch<Node: UINode> {
    private(set) var pages: [Node] = []
    private(set) var complete = true

    /// Parts that change while they are read get a second and third try.
    static func run(_ window: Node, pid: pid_t) throws -> PageSearch {
        for _ in 0..<2 {
            let search = try PageSearch(window, pid: pid)
            if search.complete { return search }
        }
        return try PageSearch(window, pid: pid)
    }

    private init(_ window: Node, pid: pid_t) throws {
        let end = ContinuousClock.now + Reading.maxTime
        var open = [window]
        var visited = 0
        while let node = open.popLast() {
            try Task.checkCancellation()
            visited += 1
            guard visited <= Reading.maxSearched, ContinuousClock.now < end,
                let found = node.values([kAXRoleAttribute, kAXChildrenAttribute, kAXIdentifierAttribute]),
                let role = found[kAXRoleAttribute] as? String, !(found[kAXChildrenAttribute] is Unreadable)
            else {
                complete = false
                return
            }
            // File panels show files outside the app and belong to macOS.
            if node.pid != pid || ["open-panel", "save-panel"].contains(found[kAXIdentifierAttribute] as? String) {
                throw DeviceError(
                    .blocked,
                    "This window shows a file dialog or a part of another app. The person has to do this step.")
            }
            if role == Reading.pageRole { pages.append(node) }
            // Below every kind of element: a page can sit in any of them.
            open += found[kAXChildrenAttribute] as? [Node] ?? []
        }
    }
}
