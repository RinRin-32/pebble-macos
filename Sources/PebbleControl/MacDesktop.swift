import AppKit
import PebbleProtocol
import ScreenCaptureKit

/// The real Mac. Works on its own queue, since asking another app can block.
public actor MacDesktop: Desktop {
    public struct Target: Sendable {
        let app: String
        let pid: pid_t
        let launched: Date?
        let window: AXNode
        let screen: ScreenWindow
        let title: String
        let scale: Scale
        let seen: [String: Seen]
        /// What had the keyboard focus. Text without a ref goes there.
        let focus: AXNode?
        let pebble: String?
        let isBrowser: Bool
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
        case menu(MenuItem, KeyCombo)
    }

    public struct FieldRef: Sendable {
        let node: AXNode
        var inPage = false
    }
    public struct MenuItem: Sendable { let node: AXNode }

    private let queue = DispatchSerialQueue(label: "pebble.desktop")
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public init() {}

    // MARK: State of the Mac

    /// Also true while another user is at the screen, or when it cannot be told.
    public nonisolated var isLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
            session[kCGSessionOnConsoleKey as String] as? Bool == true
        else { return true }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// Only looks. Asking for them is up to the app.
    public nonisolated var permissions: Permissions {
        Permissions(screen: CGPreflightScreenCaptureAccess(), accessibility: AXIsProcessTrusted())
    }

    public func apps() -> [InstalledApp] {
        var found: [String: InstalledApp] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier else { continue }
            found[id.lowercased()] = InstalledApp(
                AppInfo(bundleID: id, name: app.localizedName ?? id), running: true)
        }
        let files = FileManager.default
        let folders = [
            "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
            files.homeDirectoryForCurrentUser.path + "/Applications",
        ]
        for folder in folders {
            for name in (try? files.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".app") {
                guard let id = Bundle(path: "\(folder)/\(name)")?.bundleIdentifier, found[id.lowercased()] == nil
                else { continue }
                found[id.lowercased()] = InstalledApp(
                    AppInfo(bundleID: id, name: files.displayName(atPath: "\(folder)/\(name)")), running: false)
            }
        }
        return found.values.sorted { $0.info.name.localizedStandardCompare($1.info.name) == .orderedAscending }
    }

    // MARK: Seeing

    public func look(at app: String, screenshot: Bool, pebble: String?) async throws -> (View, Target) {
        guard
            let process = NSRunningApplication.runningApplications(withBundleIdentifier: app)
                .first(where: { !$0.isTerminated })
        else { throw DeviceError(.failed, "This app is not open on the Mac.") }
        let pid = process.processIdentifier
        let root = AXNode(pid: pid)
        // Electron apps describe their window only when asked to.
        _ = root.set("AXManualAccessibility", kCFBooleanTrue)
        guard let window = Self.frontWindow(of: root), let frame = window.frame else {
            throw DeviceError(.failed, "This app has no open window, or does not answer.")
        }
        let title = window.string(kAXTitleAttribute) ?? ""
        guard let screen = ScreenWindow.match(frame: frame, title: title, in: Self.windows(of: pid)) else {
            throw DeviceError(.failed, "The window of this app is not on the screen, or lies exactly on another one.")
        }
        let isBrowser = Self.isBrowser(process)
        var pages = WindowReader.topPages(window)
        // A browser starts to describe its page only when asked the first time.
        for _ in 0..<5 where isBrowser && pages.isEmpty {
            try await Task.sleep(for: .milliseconds(200))
            pages = WindowReader.topPages(window)
        }
        try PageRule.check(pages: pages, isBrowser: isBrowser, pebble: pebble)
        let scale = Scale(window: frame.size)
        var reader = WindowReader(window: frame, scale: scale)
        try reader.read(window)
        try PageRule.check(pages: reader.pages, isBrowser: false, pebble: pebble)

        var view = View(window: title, width: scale.width, height: scale.height, elements: reader.elements)
        let target = Target(
            app: app, pid: pid, launched: process.launchDate, window: window, screen: screen, title: title,
            scale: scale, seen: reader.seen, focus: root.node(kAXFocusedUIElementAttribute), pebble: pebble,
            isBrowser: isBrowser)
        if screenshot {
            view.jpeg = try await Self.picture(of: screen.id, pid: pid, scale: scale)
            // The page may have changed between the check and the picture.
            _ = try confirm(target)
        }
        return (view, target)
    }

    /// The window that has the app's keyboard focus, also while the app is in the background.
    private static func frontWindow(of app: AXNode) -> AXNode? {
        let window =
            app.node(kAXFocusedWindowAttribute) ?? app.node(kAXMainWindowAttribute)
            ?? app.nodes(kAXWindowsAttribute).first
        // A sheet belongs to the window under it.
        if let window, window.role == kAXSheetRole { return window.node(kAXParentAttribute) ?? window }
        return window
    }

    private static func windows(of pid: pid_t) -> [ScreenWindow] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return (list as? [[String: Any]] ?? []).compactMap { info in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
                let id = info[kCGWindowNumber as String] as? CGWindowID,
                let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds)
            else { return nil }
            return ScreenWindow(id: id, frame: frame, title: info[kCGWindowName as String] as? String)
        }
    }

    /// Anything that opens web links, and web pages saved as apps.
    private static func isBrowser(_ app: NSRunningApplication) -> Bool {
        guard let id = app.bundleIdentifier?.lowercased() else { return true }
        if id.hasPrefix("com.apple.safari") || id.contains(".app.") && id.contains("chrom") { return true }
        return NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!)
            .contains { Bundle(url: $0)?.bundleIdentifier?.lowercased() == id }
    }

    private static func picture(of id: CGWindowID, pid: pid_t, scale: Scale) async throws -> Data {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == id }),
            window.owningApplication?.processID == pid
        else { throw stale }
        let configuration = SCStreamConfiguration()
        configuration.width = scale.width
        configuration.height = scale.height
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
        guard
            let jpeg = NSBitmapImageRep(cgImage: image)
                .representation(using: .jpeg, properties: [.compressionFactor: 0.7])
        else { throw DeviceError(.failed, "The picture could not be made.") }
        return jpeg
    }

    // MARK: Checking

    private static var stale: DeviceError { DeviceError(.stale, "The window changed. Look again.") }

    /// The process, its window and its page are still the ones that were looked
    /// at. Returns the window where it is now; it may have been moved.
    private func confirm(_ target: Target) throws -> ScreenWindow {
        guard let process = NSRunningApplication(processIdentifier: target.pid), !process.isTerminated,
            process.bundleIdentifier?.lowercased() == target.app.lowercased(), process.launchDate == target.launched,
            Self.frontWindow(of: AXNode(pid: target.pid)) == target.window,
            let screen = Self.windows(of: target.pid).first(where: { $0.id == target.screen.id })
        else { throw Self.stale }
        try PageRule.check(
            pages: WindowReader.topPages(target.window), isBrowser: target.isBrowser, pebble: target.pebble)
        return screen
    }

    /// The element is still what it was. `inPlace`: also where it was.
    private func confirm(_ seen: Seen, in window: ScreenWindow, inPlace: Bool) throws {
        guard seen.node.role == seen.role, let frame = seen.node.frame else { throw Self.stale }
        guard inPlace else { return }
        let old = seen.frame.offsetBy(dx: window.frame.minX, dy: window.frame.minY)
        guard abs(old.minX - frame.minX) <= 2, abs(old.minY - frame.minY) <= 2,
            abs(old.width - frame.width) <= 2, abs(old.height - frame.height) <= 2,
            WindowReader.name(seen.node, role: seen.role) == seen.name
        else { throw Self.stale }
    }

    private func find(_ ref: String, _ target: Target) throws -> Seen {
        guard let seen = target.seen[ref] else { throw DeviceError(.failed, "There is no element \(ref).") }
        return seen
    }

    private func focus(of target: Target) -> AXNode? {
        AXNode(pid: target.pid).node(kAXFocusedUIElementAttribute)
    }

    /// Whether keys go to this field. In the background an app may not say
    /// which part of a web page has the focus, but the field itself does.
    private func hasFocus(_ node: AXNode, inPage: Bool, _ target: Target) -> Bool {
        guard let focus = focus(of: target) else { return inPage && node.bool(kAXFocusedAttribute) == true }
        return focus == node
    }

    // MARK: Planning

    public func plan(_ act: Act, on target: Target) throws -> [Step] {
        let screen = try confirm(target)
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
            guard focus(of: target) == target.focus else { throw Self.stale }
            if combo.modifiers.contains(.command), let item = menuItem(combo, target.pid) {
                return [.menu(MenuItem(node: item), combo)]
            }
            return [.key(combo, target.focus.map { FieldRef(node: $0) })]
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
            let actions = seen.node.actions
            if count == 1 {
                if button == .left, actions.contains(kAXPressAction) { return [.press(ref)] }
                if button == .left, WindowReader.textRoles.contains(seen.role), !seen.inPage { return [.focus(ref)] }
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
        let field: AXNode
        var steps: [Step] = []
        var known: Seen?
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
        let role = field.role
        let secure = known?.secure ?? WindowReader.isSecure(role: role, subrole: field.string(kAXSubroleAttribute))
        let direct =
            WindowReader.textRoles.contains(role) && !secure && !(known?.inPage ?? true)
            && field.canSet(kAXSelectedTextAttribute)
        if direct { return steps + TextChunks.split(text).map { .insert($0, place) } }
        return steps
            + TextChunks.keystrokes(text).map { piece in
                switch piece {
                case .text(let text): .text(text, place)
                case .returnKey: .key(.returnKey, place)
                case .tabKey: .key(.tab, place)
                }
            }
    }

    private func middle(_ seen: Seen, _ target: Target) -> (Double, Double) {
        (seen.shown.midX * target.scale.factor, seen.shown.midY * target.scale.factor)
    }

    /// The menu bar entry of a shortcut. Not the Apple menu, and in the app's
    /// own menu not the entries below Services, which belong to other apps.
    private func menuItem(_ combo: KeyCombo, _ pid: pid_t) -> AXNode? {
        guard combo.key.count == 1, let bar = AXNode(pid: pid).node(kAXMenuBarAttribute) else { return nil }
        let menus = bar.nodes(kAXChildrenAttribute).dropFirst().compactMap { $0.nodes(kAXChildrenAttribute).first }
        for (index, menu) in menus.enumerated() {
            for item in menu.nodes(kAXChildrenAttribute) {
                if Self.matches(item, combo) { return item }
                guard index > 0, let submenu = item.nodes(kAXChildrenAttribute).first else { continue }
                if let found = submenu.nodes(kAXChildrenAttribute).first(where: { Self.matches($0, combo) }) {
                    return found
                }
            }
        }
        return nil
    }

    private static func matches(_ item: AXNode, _ combo: KeyCombo) -> Bool {
        guard let found = item.values([kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute]),
            (found[kAXMenuItemCmdCharAttribute] as? String)?.lowercased() == combo.key
        else { return false }
        // Bits: 1 shift, 2 option, 4 control, 8 without command.
        var bits = 0
        if combo.modifiers.contains(.shift) { bits |= 1 }
        if combo.modifiers.contains(.option) { bits |= 2 }
        if combo.modifiers.contains(.control) { bits |= 4 }
        return (found[kAXMenuItemCmdModifiersAttribute] as? Int ?? 0) == bits
    }

    // MARK: Acting

    public func send(_ step: Step, to target: Target, gate: Gate) throws {
        let screen = try confirm(target)
        switch step {
        case .press(let ref): try perform(kAXPressAction, ref, target, screen, gate)
        case .showMenu(let ref): try perform(kAXShowMenuAction, ref, target, screen, gate)
        case .focus(let ref):
            let seen = try find(ref, target)
            try confirm(seen, in: screen, inPlace: true)
            try gate { try Self.check(seen.node.set(kAXFocusedAttribute, kCFBooleanTrue)) }
            // Web pages follow a little later.
            for _ in 0..<10 where !hasFocus(seen.node, inPage: seen.inPage, target) { usleep(50_000) }
            guard hasFocus(seen.node, inPage: seen.inPage, target) else {
                throw DeviceError(.failed, "This element does not take the keyboard.")
            }
        case .mouse(let x, let y, let ref, let button, let number):
            if let ref { try confirm(find(ref, target), in: screen, inPlace: true) }
            guard screen.frame.size == target.screen.frame.size,
                let point = target.scale.point(x: x, y: y, in: screen.frame)
            else { throw Self.stale }
            try gate { try Events.click(point, window: screen, pid: target.pid, button: button, number: number) }
        case .scroll(let x, let y, let direction):
            guard let point = target.scale.point(x: x, y: y, in: screen.frame) else { throw Self.stale }
            try gate { try Events.scroll(point, window: screen, pid: target.pid, direction: direction) }
            usleep(15_000)
        case .insert(let text, let field):
            guard hasFocus(field.node, inPage: field.inPage, target) else { throw Self.stale }
            try gate { try Self.check(field.node.set(kAXSelectedTextAttribute, text as CFString)) }
        case .text(let text, let field):
            guard hasFocus(field.node, inPage: field.inPage, target) else { throw Self.stale }
            try gate { try Events.text(text, pid: target.pid) }
            usleep(5_000)
        case .key(let combo, let field):
            if let field {
                guard hasFocus(field.node, inPage: field.inPage, target) else { throw Self.stale }
            } else if focus(of: target) != nil {
                throw Self.stale
            }
            guard let code = Events.code(for: combo.key) else {
                throw DeviceError(.failed, "This keyboard has no key \(combo.key).")
            }
            try gate { try Events.key(code, flags: combo.modifiers.flags, pid: target.pid) }
            usleep(15_000)
        case .menu(let item, let combo):
            guard Self.matches(item.node, combo) else { throw Self.stale }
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

extension KeyCombo {
    static let returnKey = KeyCombo(key: "return")
    static let tab = KeyCombo(key: "tab")
}
