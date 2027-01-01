import ApplicationServices
import PebbleProtocol

public typealias MacDesktop = WindowDesktop<RealMac>

extension WindowDesktop where System == RealMac {
    public init() { self.init(system: RealMac()) }
}

/// Sees and uses the window of one app, and checks before every event that it
/// is still the same. Works on its own queue, since asking another app can block.
public actor WindowDesktop<System: MacSystem>: Desktop {
    public typealias Node = System.Node

    public struct Target: Sendable {
        let process: MacProcess
        let window: Node
        let screen: ScreenWindow
        let title: String
        let scale: Scale
        let seen: [String: Seen<Node>]
        /// What had the keyboard focus. Text without a ref goes there.
        let focus: Node?
        let pebble: String?
        let pages = Pages()
    }

    /// The web pages found by the latest search for a look, to ask for their
    /// address again. Only used on the desktop's own queue.
    final class Pages: @unchecked Sendable {
        fileprivate var found: [Node] = []
    }

    /// Each is safe to stop after.
    public enum Step: Sendable {
        case press(String)
        case showMenu(String)
        case focus(String)
        case mouse(x: Double, y: Double, ref: String?, MouseButton, number: Int)
        case scroll(x: Double, y: Double, Direction)
        /// Puts text at the cursor through accessibility.
        case insert(String, FieldRef)
        case text(String, FieldRef)
        case key(KeyCombo, FieldRef?)
        case menu(MenuItem, KeyCombo, FieldRef?)
    }

    public struct FieldRef: Sendable {
        let node: Node
        var inPage = false
    }
    public struct MenuItem: Sendable { let node: Node }

    private let queue = DispatchSerialQueue(label: "pebble.desktop")
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let system: System
    /// The latest answer: a process does not change who signed it.
    private var signed: (process: MacProcess, signer: String?)?

    init(system: System) { self.system = system }

    public nonisolated var isLocked: Bool { system.isLocked }
    public nonisolated var permissions: Permissions { system.permissions }
    public nonisolated func isBrowser(_ bundleID: String) -> Bool {
        Browsers.contains(bundleID, handlers: system.webHandlers)
    }
    public func apps() -> [InstalledApp] { system.apps() }

    public func signer(of app: String) -> String? {
        system.process(bundleID: app).map(signer) ?? system.signer(bundleID: app)
    }

    public func signer(of target: Target) -> String? { signer(target.process) }

    private func signer(_ process: MacProcess) -> String? {
        if let signed, signed.process == process { return signed.signer }
        let signer = system.signer(of: process.pid)
        signed = (process, signer)
        return signer
    }

    public func isPebble(_ app: String) -> Bool {
        app.lowercased() == BlockedApps.pebble
            || system.process(bundleID: app).map(isPebble) ?? isOwn(system.signer(bundleID: app))
    }

    /// This very process, or another one that is pebble by its name or by who
    /// signed it. Every app of the same developer counts.
    private func isPebble(_ process: MacProcess) -> Bool {
        process.pid == system.ownPid || process.bundleID.lowercased() == BlockedApps.pebble
            || isOwn(signer(process))
    }

    private func isOwn(_ signer: String?) -> Bool { signer != nil && signer == system.ownSigner }

    public func open(_ app: String, gate: Gate) throws {
        if isPebble(app) { throw DeviceError.pebbleItself }
        try gate {
            guard system.open(bundleID: app) else {
                throw DeviceError(.failed, "There is no such app on this Mac.")
            }
        }
    }

    // MARK: Seeing

    public func look(at app: String, screenshot: Bool, pebble: String?) async throws -> (View, Target) {
        guard let process = system.process(bundleID: app) else {
            throw DeviceError(.failed, "This app is not open on the Mac. Use open first.")
        }
        if isPebble(process) { throw DeviceError.pebbleItself }
        let pid = process.pid
        let root = system.root(of: pid)
        // Electron apps describe their window only when asked to.
        _ = root.set("AXManualAccessibility", true)
        guard let window = Self.frontWindow(of: root), let frame = window.frame else {
            throw DeviceError(.failed, "This app has no open window, or does not answer.")
        }
        let title = window.string(kAXTitleAttribute) ?? ""
        guard window.bool(kAXMinimizedAttribute) != true,
            let screen = ScreenWindow.match(frame: frame, title: title, in: system.windows(of: pid))
        else {
            throw DeviceError(
                .failed, "The window of this app is not on the screen, or cannot be told from another one.")
        }
        _ = try searchPages(window, pid: pid, pebble)
        let scale = Scale(window: frame.size)
        var reader = WindowReader<Node>(window: frame, scale: scale)
        try reader.read(window)

        var view = View(
            window: title, width: scale.width, height: scale.height, elements: reader.elements,
            more: reader.more)
        let target = Target(
            process: process, window: window, screen: screen, title: title,
            scale: scale, seen: reader.seen, focus: root.node(kAXFocusedUIElementAttribute), pebble: pebble)
        if screenshot {
            view.jpeg = try await system.picture(of: screen.id, pid: pid, scale: scale)
        }
        // The window may have changed while it was read and photographed.
        _ = try searchAndConfirm(target)
        guard reader.pages.allSatisfy(target.pages.found.contains) else { throw Self.stale }
        return (view, target)
    }

    /// The window that has the app's keyboard focus, also while the app is in the background.
    private static func frontWindow(of app: Node) -> Node? {
        let window =
            app.node(kAXFocusedWindowAttribute) ?? app.node(kAXMainWindowAttribute)
            ?? app.nodes(kAXWindowsAttribute).first
        // A sheet belongs to the window under it.
        if let window, window.role == kAXSheetRole { return window.node(kAXParentAttribute) ?? window }
        return window
    }

    // MARK: Checking

    private static var stale: DeviceError { DeviceError(.stale, "The window changed. Look again.") }

    /// The process, its window and its page are still the ones that were looked
    /// at. Returns the window where it is now; it may have been moved.
    private func confirm(_ target: Target) throws -> ScreenWindow {
        let pid = target.process.pid
        if isPebble(target.process) { throw DeviceError.pebbleItself }
        guard system.process(pid: pid) == target.process,
            Self.frontWindow(of: system.root(of: pid)) == target.window,
            target.window.bool(kAXMinimizedAttribute) != true, let frame = target.window.frame,
            let screen = system.windows(of: pid).first(where: { $0.id == target.screen.id }),
            screen.onScreen, screen.isAt(frame)
        else { throw Self.stale }
        // The pages known from the latest search. Quick enough for every event.
        try checkPages(target.pages.found, complete: true, target.pebble)
        return screen
    }

    private func checkPages(_ pages: [Node], complete: Bool, _ pebble: String?) throws {
        try PageRule.check(
            pages: pages.map { $0.value(kAXURLAttribute) as? URL }, complete: complete, pebble: pebble)
    }

    /// All pages in the window, new ones too.
    private func searchPages(_ window: Node, pid: pid_t, _ pebble: String?) throws -> [Node] {
        let search = try PageSearch.run(window, pid: pid)
        try checkPages(search.pages, complete: search.complete, pebble)
        return search.pages
    }

    /// The search takes time, so everything else is checked again after it.
    private func searchAndConfirm(_ target: Target) throws -> ScreenWindow {
        _ = try confirm(target)
        target.pages.found = try searchPages(target.window, pid: target.process.pid, target.pebble)
        return try confirm(target)
    }

    /// Keys go to an open menu, whatever has the focus; only Escape may. A
    /// click or a turn of the wheel could land in it too.
    private func checkNoMenu(_ target: Target) throws {
        if system.windows(of: target.process.pid).contains(where: { $0.isMenu && $0.onScreen }) {
            throw DeviceError(.failed, "A menu is open. Click an entry by ref, or press escape first.")
        }
    }

    private func checkFocus(_ field: FieldRef?, _ target: Target) throws {
        if let field {
            guard hasFocus(field.node, inPage: field.inPage, target) else { throw Self.stale }
        } else if focus(of: target) != nil {
            throw Self.stale
        }
    }

    /// The element is still what it was. `inPlace`: also where it was.
    private func confirm(_ seen: Seen<Node>, in window: ScreenWindow, inPlace: Bool) throws {
        guard seen.node.role == seen.role, let frame = seen.node.frame else { throw Self.stale }
        guard inPlace else { return }
        let old = seen.frame.offsetBy(dx: window.frame.minX, dy: window.frame.minY)
        guard abs(old.minX - frame.minX) <= 2, abs(old.minY - frame.minY) <= 2,
            abs(old.width - frame.width) <= 2, abs(old.height - frame.height) <= 2,
            Reading.name(seen.node, role: seen.role) == seen.name
        else { throw Self.stale }
    }

    private func find(_ ref: String, _ target: Target) throws -> Seen<Node> {
        guard let seen = target.seen[ref] else { throw DeviceError(.failed, "There is no element \(ref).") }
        return seen
    }

    private func focus(of target: Target) -> Node? {
        system.root(of: target.process.pid).node(kAXFocusedUIElementAttribute)
    }

    /// Whether keys go to this field. In the background an app may not say
    /// which part of a web page has the focus, but the field itself does.
    private func hasFocus(_ node: Node, inPage: Bool, _ target: Target) -> Bool {
        guard let focus = focus(of: target) else { return inPage && node.bool(kAXFocusedAttribute) == true }
        return focus == node
    }

    // MARK: Planning

    public func plan(_ act: Act, on target: Target) throws -> Plan<Step> {
        let steps = try steps(for: act, on: target)
        var plan = Plan(steps: steps, facts: try facts(act, steps, target))
        if case .mouse? = steps.first, !system.isInFront(target.process.pid) {
            plan.note =
                "The app is in the background and may ignore this click. If nothing changed, do not repeat it: "
                + "click a button or link by ref, or ask the person to bring the app to the front."
        }
        return plan
    }

    /// What the act would touch. Read again, not taken from the look: a dialog
    /// or another button may be there by now.
    private func facts(_ act: Act, _ steps: [Step], _ target: Target) throws -> Facts {
        guard let frame = target.window.frame else { throw Self.stale }
        var reader = WindowReader<Node>(window: frame, scale: target.scale)
        try reader.read(target.window)
        let now = Array(reader.seen.values)
        var facts = Facts(window: target.title)
        let isModal = target.window.bool(kAXModalAttribute) == true
        facts.dialog = now.contains(where: \.inDialog) || isModal
        facts.dialogButtons =
            reader.more
            ? nil
            : now.filter {
                ($0.inDialog || isModal) && Reading.pressRoles.contains($0.role) && !Self.isWindowButton($0.node)
            }.map(\.name).sorted()
        // It comes after what it covers, so in a long window it may not have been read.
        if reader.more, !facts.dialog {
            let children = target.window.value(kAXChildrenAttribute) as? [Node]
            facts.dialog = children?.contains { $0.role == kAXSheetRole } ?? true
        }
        facts.pages = !target.pages.found.isEmpty
        facts.defaultButton = target.window.node(kAXDefaultButtonAttribute).map {
            Reading.label($0, role: kAXButtonRole)
        }
        func part(_ node: Node) throws -> Facts.Part {
            let role = node.role
            guard !role.isEmpty else { throw Self.stale }
            let known = now.first { $0.node == node }
            let subrole = node.string(kAXSubroleAttribute)
            return Facts.Part(
                role: role, label: Reading.label(node, role: role), secure: Reading.isSecure(node),
                inPage: known?.inPage ?? facts.pages, inDialog: isModal || known?.inDialog ?? facts.dialog,
                inRow: known?.inRow ?? false, isTab: subrole == "AXTabButton",
                isSearch: subrole == kAXSearchFieldSubrole)
        }

        func writable(_ node: Node, focusFirst: Bool = false) throws -> Facts.Part {
            var part = try part(node)
            if Judge.isText(part) {
                part.selected = Reading.selected(node, role: part.role, focusFirst: focusFirst)
            }
            return part
        }

        switch act {
        case .click(let place, _, _):
            var nodes: [Node] = []
            var point: (x: Double, y: Double)?
            switch place {
            case .ref(let ref):
                let seen = try find(ref, target)
                nodes = [seen.node]
                // Pressed as an element, nothing else is touched.
                if case .mouse(let x, let y, _, _, _)? = steps.first { point = (x, y) }
            case .point(let x, let y): point = (x, y)
            }
            if case .press(let ref)? = steps.first {
                nodes = [try find(ref, target).node]
            } else if let point {
                // Something that was not read could lie there.
                if nodes.isEmpty, reader.more { return facts }
                let spot = CGPoint(
                    x: (point.x + 0.5) / target.scale.factor, y: (point.y + 0.5) / target.scale.factor)
                let here = now.filter { $0.shown.contains(spot) }.sorted {
                    $0.shown.width * $0.shown.height < $1.shown.width * $1.shown.height
                }
                if nodes.isEmpty { nodes = here.prefix(1).map(\.node) }
                let first = nodes.first
                nodes += here.filter { $0.node != first && Reading.pressRoles.contains($0.role) }.map(\.node)
            }
            facts.parts = try nodes.map(part)
        case .type(_, let ref):
            facts.asKeys = !steps.contains { if case .insert = $0 { true } else { false } }
            if let ref {
                let focusFirst = if case .focus? = steps.first { true } else { false }
                facts.parts = [try writable(find(ref, target).node, focusFirst: focusFirst)]
            } else if let focus = focus(of: target) {
                facts.parts = [try writable(focus)]
            }
        case .key:
            if let focus = focus(of: target) { facts.parts = [try writable(focus)] }
            if case .menu(let item, _, _)? = steps.first { facts.menu = item.node.string(kAXTitleAttribute) ?? "" }
        case .scroll: break
        }
        return facts
    }

    /// The buttons in the title bar.
    private static func isWindowButton(_ node: Node) -> Bool {
        let subroles = [
            kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole, kAXFullScreenButtonSubrole,
        ]
        return node.string(kAXSubroleAttribute).map(subroles.contains) == true
    }

    private func steps(for act: Act, on target: Target) throws -> [Step] {
        let screen = try searchAndConfirm(target)
        guard screen.frame.size == target.screen.frame.size,
            target.window.string(kAXTitleAttribute) ?? "" == target.title
        else { throw Self.stale }
        switch act {
        case .click(let place, let button, let count):
            return try planClick(place, button, count, target, screen)
        case .type(let text, let ref):
            return try planText(text, ref, target, screen)
        case .key(let combo):
            // Without this a key could land in a field the person moved to meanwhile.
            guard combo == .escape || focus(of: target) == target.focus else { throw Self.stale }
            let field = target.focus.map { FieldRef(node: $0) }
            if combo.mayBeShortcut {
                if let item = try menuItem(combo, target.process.pid) {
                    return [.menu(MenuItem(node: item), combo, field)]
                }
                guard combo.isSafeWithoutMenu else {
                    throw DeviceError(.unsupported, "The app has no menu entry with this shortcut.")
                }
            }
            return [.key(combo, field)]
        case .scroll(let ref, let direction, let amount):
            var x = Double(target.scale.width) / 2
            var y = Double(target.scale.height) / 2
            if let ref {
                let seen = try find(ref, target)
                try confirm(seen, in: screen, inPlace: true)
                (x, y) = middle(seen, target)
            }
            return Array(repeating: .scroll(x: x, y: y, direction), count: amount)
        }
    }

    private func planClick(
        _ place: Place, _ button: MouseButton, _ count: Int, _ target: Target, _ screen: ScreenWindow
    ) throws -> [Step] {
        switch place {
        case .point(let x, let y):
            guard let point = target.scale.point(x: x, y: y, in: screen.frame) else {
                throw DeviceError(.failed, "This point is outside the window.")
            }
            if button == .left, count == 1, let ref = pressable(at: point, target, screen) { return [.press(ref)] }
            return (1...count).map { .mouse(x: x, y: y, ref: nil, button, number: $0) }
        case .ref(let ref):
            let seen = try find(ref, target)
            try confirm(seen, in: screen, inPlace: true)
            if seen.node.bool(kAXEnabledAttribute) == false {
                throw DeviceError(.failed, "This element is switched off in the app.")
            }
            if seen.role == kAXMenuItemRole { try checkEntry(seen.node) }
            let actions = seen.node.actions
            if count == 1 {
                if button == .left, actions.contains(kAXPressAction) { return [.press(ref)] }
                if button == .left, Reading.textRoles.contains(seen.role), !seen.inPage { return [.focus(ref)] }
                if button == .right, actions.contains(kAXShowMenuAction) { return [.showMenu(ref)] }
            }
            let (x, y) = middle(seen, target)
            return (1...count).map { .mouse(x: x, y: y, ref: ref, button, number: $0) }
        }
    }

    /// The button at a point. Pressing it works in the background, where many
    /// apps take a plain click only as "come to the front". Not in web pages
    /// and under sheets, where something else may cover it.
    private func pressable(at point: CGPoint, _ target: Target, _ screen: ScreenWindow) -> String? {
        if target.seen.values.contains(where: { $0.role == kAXSheetRole }) { return nil }
        let place = CGPoint(x: point.x - screen.frame.minX, y: point.y - screen.frame.minY)
        let decoration: Set<String> = [kAXStaticTextRole, kAXImageRole]
        let top = target.seen
            .filter { $0.value.shown.contains(place) && !decoration.contains($0.value.role) }
            .min { $0.value.shown.width * $0.value.shown.height < $1.value.shown.width * $1.value.shown.height }
        let roles: Set<String> = [
            kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole,
            kAXDisclosureTriangleRole,
        ]
        guard let (ref, seen) = top, !seen.inPage, roles.contains(seen.role),
            (try? confirm(seen, in: screen, inPlace: true)) != nil,
            seen.node.bool(kAXEnabledAttribute) != false, seen.node.actions.contains(kAXPressAction)
        else { return nil }
        return ref
    }

    private func planText(_ text: String, _ ref: String?, _ target: Target, _ screen: ScreenWindow) throws -> [Step] {
        let field: Node
        var steps: [Step] = []
        var known: Seen<Node>?
        if let ref {
            let seen = try find(ref, target)
            try confirm(seen, in: screen, inPlace: true)
            (field, known) = (seen.node, seen)
            if !hasFocus(field, inPage: seen.inPage, target) { steps = [.focus(ref)] }
        } else {
            guard let focus = focus(of: target) else {
                throw DeviceError(.failed, "Nothing in this app takes text now. Give a ref.")
            }
            guard focus == target.focus, focus.node(kAXWindowAttribute) == target.window else { throw Self.stale }
            field = focus
            known = target.seen.values.first { $0.node == focus }
        }
        // Web pages often take the text but do not notice it, so they get keys.
        let place = FieldRef(node: field, inPage: known?.inPage ?? false)
        let secure = known?.secure ?? Reading.isSecure(field)
        let direct =
            Reading.textRoles.contains(field.role) && !secure && !(known?.inPage ?? true)
            && field.canSet(kAXSelectedTextAttribute)
        if direct { return steps + TextChunks.split(text).map { .insert($0, place) } }
        // As a key it would leave the field, and the rest would go elsewhere.
        if text.contains("\t") {
            throw DeviceError(.failed, "This field takes no tabs. Type each field by its ref.")
        }
        return steps
            + TextChunks.keystrokes(text).map { piece in
                switch piece {
                case .text(let text): .text(text, place)
                case .returnKey: .key(.returnKey, place)
                }
            }
    }

    private func middle(_ seen: Seen<Node>, _ target: Target) -> (Double, Double) {
        (seen.shown.midX * target.scale.factor, seen.shown.midY * target.scale.factor)
    }

    /// The menu bar entry of a shortcut. Entries that act outside the app, in
    /// the Apple menu and below Services in the app's own menu, are refused.
    private func menuItem(_ combo: KeyCombo, _ pid: pid_t) throws -> Node? {
        guard let bar = system.root(of: pid).node(kAXMenuBarAttribute) else { return nil }
        var found: Node?
        var open = bar.nodes(kAXChildrenAttribute).enumerated().map { (node: $1, menu: $0, depth: 0) }
        var visited = 0
        while let (node, menu, depth) = open.popLast() {
            visited += 1
            guard visited <= 3000 else { throw DeviceError(.failed, "The menus of this app are too long to check.") }
            if Self.matches(node, combo) {
                // 0 is the Apple menu, 1 the app's. Depth 2 is an entry of a
                // menu, 4 one of a submenu.
                if menu == 0 || menu == 1 && depth > 2 {
                    throw DeviceError(.unsupported, "This shortcut is not one of the app itself.")
                }
                try checkEntry(node)
                found = node
            }
            open += node.nodes(kAXChildrenAttribute).map { ($0, menu, depth + 1) }
        }
        return found
    }

    /// Menu entries that hand something to other apps: services, web search,
    /// sharing, look up, and filling in passwords or cards. And those that open
    /// developer tools, which can run anything inside the app.
    private func checkEntry(_ item: Node) throws {
        let foreign = [
            "_processRequest:", "_searchWithGoogleFromMenu:", "_performStandardShareMenuItem:", "_rvMenuItemAction",
        ]
        let names = [
            kAXIdentifierAttribute, kAXTitleAttribute, kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute,
        ]
        guard let found = item.values(names), !found.values.contains(where: { $0 is Unreadable })
        else { throw Self.stale }
        let id = found[kAXIdentifierAttribute] as? String ?? ""
        if foreign.contains(id) || id.hasPrefix("_handleInsertFrom") {
            throw DeviceError(.unsupported, "This menu entry uses other apps or saved passwords.")
        }
        // 2: command and option.
        let shortcut =
            found[kAXMenuItemCmdModifiersAttribute] as? Int == 2 ? found[kAXMenuItemCmdCharAttribute] as? String : nil
        if DeveloperTools.opens(title: found[kAXTitleAttribute] as? String ?? "", id: id, commandOption: shortcut) {
            throw DeveloperTools.refused(.unsupported)
        }
    }

    private static func matches(_ item: Node, _ combo: KeyCombo) -> Bool {
        let names = [kAXMenuItemCmdCharAttribute, kAXMenuItemCmdVirtualKeyAttribute, kAXMenuItemCmdModifiersAttribute]
        guard let found = item.values(names) else { return false }
        if let code = KeyCombo.named[combo.key] {
            guard (found[kAXMenuItemCmdVirtualKeyAttribute] as? Int).map({ $0 == Int(code) }) == true else {
                return false
            }
        } else {
            guard (found[kAXMenuItemCmdCharAttribute] as? String)?.lowercased() == combo.key else { return false }
        }
        // Bits: 1 shift, 2 option, 4 control, 8 without command.
        var bits = combo.modifiers.contains(.command) ? 0 : 8
        if combo.modifiers.contains(.shift) { bits |= 1 }
        if combo.modifiers.contains(.option) { bits |= 2 }
        if combo.modifiers.contains(.control) { bits |= 4 }
        return (found[kAXMenuItemCmdModifiersAttribute] as? Int ?? 0) == bits
    }

    // MARK: Acting

    public func send(_ step: Step, to target: Target, gate: Gate) throws {
        let screen = try confirm(target)
        let pid = target.process.pid
        switch step {
        case .press(let ref): try perform(kAXPressAction, ref, target, screen, gate)
        case .showMenu(let ref): try perform(kAXShowMenuAction, ref, target, screen, gate)
        case .focus(let ref):
            let seen = try find(ref, target)
            try confirm(seen, in: screen, inPlace: true)
            try gate { try Self.check(seen.node.set(kAXFocusedAttribute, true)) }
            // Web pages follow a little later.
            for _ in 0..<10 where !hasFocus(seen.node, inPage: seen.inPage, target) { system.pause(milliseconds: 50) }
            guard hasFocus(seen.node, inPage: seen.inPage, target) else {
                throw DeviceError(.failed, "This element does not take the keyboard.")
            }
        case .mouse(let x, let y, let ref, let button, let number):
            // The click goes to whatever is there now, also a new page.
            let screen = try searchAndConfirm(target)
            try checkNoMenu(target)
            if let ref { try confirm(find(ref, target), in: screen, inPlace: true) }
            guard screen.frame.size == target.screen.frame.size,
                let point = target.scale.point(x: x, y: y, in: screen.frame)
            else { throw Self.stale }
            try gate { try system.send(.click(point, screen, button, number: number), to: pid) }
        case .scroll(let x, let y, let direction):
            try checkNoMenu(target)
            guard let point = target.scale.point(x: x, y: y, in: screen.frame) else { throw Self.stale }
            try gate { try system.send(.scroll(point, screen, direction), to: pid) }
            system.pause(milliseconds: 15)
        case .insert(let text, let field):
            try checkFocus(field, target)
            try checkNoMenu(target)
            try gate { try Self.check(field.node.set(kAXSelectedTextAttribute, text)) }
        case .text(let text, let field):
            try checkFocus(field, target)
            try checkNoMenu(target)
            try gate { try system.send(.text(text), to: pid) }
            system.pause(milliseconds: 5)
        case .key(let combo, let field):
            // An open menu may have taken the focus; Escape closes it.
            if combo != .escape {
                try checkFocus(field, target)
                try checkNoMenu(target)
            }
            try gate { try system.send(.key(combo), to: pid) }
            system.pause(milliseconds: 15)
        case .menu(let item, let combo, let field):
            guard Self.matches(item.node, combo) else { throw Self.stale }
            try checkEntry(item.node)
            try checkFocus(field, target)
            try checkNoMenu(target)
            if item.node.bool(kAXEnabledAttribute) == false {
                throw DeviceError(.failed, "The app does not offer this shortcut now.")
            }
            try gate { try Self.check(item.node.perform(kAXPressAction)) }
        }
    }

    private func perform(
        _ action: String, _ ref: String, _ target: Target, _ screen: ScreenWindow, _ gate: Gate
    ) throws {
        let seen = try find(ref, target)
        try confirm(seen, in: screen, inPlace: true)
        if seen.role == kAXMenuItemRole { try checkEntry(seen.node) }
        try gate { try Self.check(seen.node.perform(action)) }
    }

    private static func check(_ error: AXError) throws {
        switch error {
        // An app that opens a menu or dialog answers only when it is closed.
        case .success, .cannotComplete: return
        case .invalidUIElement: throw stale
        default: throw DeviceError(.failed, "The app did not accept this.")
        }
    }
}

extension DeviceError {
    static let pebbleItself = DeviceError(.blocked, "This app is pebble. An agent can never use it.")
}

extension KeyCombo {
    static let returnKey = KeyCombo(key: "return")
    static let escape = KeyCombo(key: "escape")
}
