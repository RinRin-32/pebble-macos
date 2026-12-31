import ApplicationServices
import PebbleProtocol
import Testing

@testable import PebbleControl

private let pebble = "https://pebble.example"
private let press = [kAXPressAction as String]
private let open: Gate = { try $0() }

private func at(_ x: Double, _ y: Double, _ w: Double = 40, _ h: Double = 20) -> CGRect {
    CGRect(x: FakeSystem.frame.minX + x, y: FakeSystem.frame.minY + y, width: w, height: h)
}

private func code(_ body: () async throws -> Void) async -> ErrorCode? {
    do { try await body() } catch { return (error as? DeviceError)?.code }
    return nil
}

extension WindowDesktop {
    fileprivate func look(screenshot: Bool = false) async throws -> (View, Target) {
        try await look(at: calculator, screenshot: screenshot, pebble: pebble)
    }

    /// Plans and sends all steps.
    fileprivate func act(_ act: Act, _ target: Target, gate: Gate = open) async throws {
        for step in try plan(act, on: target).steps { try send(step, to: target, gate: gate) }
    }
}

private func click(_ ref: String) -> Act { .click(.ref(ref), button: .left, count: 1) }
private func click(_ x: Double, _ y: Double) -> Act { .click(.point(x: x, y: y), button: .left, count: 1) }

@Test func elementsOfTheWindow() async throws {
    let list = FakeNode(
        "AXScrollArea", nil, at(0, 100, 100, 50),
        [
            FakeNode("AXTextArea", "Text", at(0, 100, 100, 5000), value: "abc"),
            FakeNode("AXButton", "Scrolled away", at(0, 180)),
        ])
    let mac = FakeSystem([
        FakeNode("AXGroup", nil, at(0, 0, 400, 300), [FakeNode("AXButton", "Seven", at(10, 10))]),
        FakeNode("AXButton", "Outside", at(500, 10)), list,
    ])
    let (view, _) = try await WindowDesktop(system: mac).look()
    #expect(
        view.elements == [
            Element(ref: "e1", role: "button", name: "Seven", x: 10, y: 10, w: 40, h: 20),
            Element(ref: "e2", role: "textarea", name: "Text", value: "abc", x: 0, y: 100, w: 100, h: 50),
        ])
    #expect((view.width, view.height, view.more) == (400, 300, false))
}

@Test func passwordsAreNeverRead() async throws {
    let inside = FakeNode("AXStaticText", nil, at(10, 10), value: "SECRET")
    let secret = FakeNode(
        "AXTextField", "Password", at(10, 10), value: "SECRET", subrole: "AXSecureTextField", [inside])
    let mac = FakeSystem([secret])
    let desktop = WindowDesktop(system: mac)
    let (view, target) = try await desktop.look()
    #expect(view.elements == [Element(ref: "e1", role: "password", name: "Password", x: 10, y: 10, w: 40, h: 20)])
    secret.settable = ["AXSelectedText"]
    mac.focus(secret)
    try await desktop.act(.type("ab", ref: "e1"), target)
    #expect(mac.events == [.text("a"), .text("b")])
    #expect(!secret.read.contains("AXValue"))
    #expect(!inside.read.contains("AXValue"))
}

@Test func aLongWindowSaysSo() async throws {
    let buttons = (0..<(Reading.maxElements + 5)).map { FakeNode("AXButton", "\($0)", at(10, 10)) }
    let (view, _) = try await WindowDesktop(system: FakeSystem(buttons)).look()
    #expect(view.elements.count == Reading.maxElements)
    #expect(view.more)
}

@Test func onlyThePictureOfThisWindow() async throws {
    let mac = FakeSystem()
    mac.screenWindows.append(ScreenWindow(id: 2, frame: at(0, 0), title: "Other"))
    let desktop = WindowDesktop(system: mac)
    #expect(try await desktop.look().0.jpeg == nil)
    #expect(mac.pictures.isEmpty)
    #expect(try await desktop.look(screenshot: true).0.jpeg == Data([1]))
    #expect(mac.pictures == [1])
}

@Test func pebblesPageIsNeverSeenOrUsed() async throws {
    let page = FakeNode("AXWebArea", "Page", at(0, 0, 400, 300))
    page["AXURL"] = URL(string: "https://other.example")
    let mac = FakeSystem([FakeNode("AXGroup", nil, at(0, 0, 400, 300), [page])])
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    page["AXURL"] = URL(string: pebble + "/chat")
    #expect(await code { _ = try await desktop.look() } == .blocked)
    #expect(await code { _ = try await desktop.plan(click(5, 5), on: target) } == .blocked)
    // It loads while the picture is taken.
    page["AXURL"] = URL(string: "https://other.example")
    mac.onPicture = { page["AXURL"] = URL(string: pebble) }
    #expect(await code { _ = try await desktop.look(screenshot: true) } == .blocked)
}

@Test func pebbleInsideAnotherPage() async {
    let inner = FakeNode("AXWebArea", "Inner", at(0, 0))
    inner["AXURL"] = URL(string: pebble)
    let outer = FakeNode("AXWebArea", "Outer", at(0, 0, 400, 300), [inner])
    outer["AXURL"] = URL(string: "https://other.example")
    #expect(await code { _ = try await WindowDesktop(system: FakeSystem([outer])).look() } == .blocked)
}

@Test func aWindowThatCannotBeSearchedIsNotUsed() async throws {
    let page = FakeNode("AXWebArea", "Page", at(0, 0, 400, 300))
    let desktop = WindowDesktop(system: FakeSystem([page]))
    // No address.
    #expect(await code { _ = try await desktop.look() } == .blocked)
    page["AXURL"] = URL(string: "https://other.example")
    let (_, target) = try await desktop.look()
    // A part that does not answer, and more than can be looked at.
    let silent = FakeNode("AXGroup")
    silent.answers = false
    page["AXChildren"] = [silent]
    #expect(await code { _ = try await desktop.plan(click(5, 5), on: target) } == .blocked)
    page["AXChildren"] = (0...Reading.maxSearched).map { _ in FakeNode("AXGroup") }
    #expect(await code { _ = try await desktop.look() } == .blocked)
}

@Test func aPageThatAppearsBeforeTheClick() async throws {
    let mac = FakeSystem()
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    let steps = try await desktop.plan(click(5, 5), on: target).steps
    let page = FakeNode("AXWebArea", "Page", at(0, 0))
    page["AXURL"] = URL(string: pebble)
    mac.window["AXChildren"] = [page]
    #expect(await code { try await desktop.send(steps[0], to: target, gate: open) } == .blocked)
    #expect(mac.events.isEmpty)
}

@Test func aPageThatAppearsInThePicture() async {
    let mac = FakeSystem()
    mac.onPicture = {
        let page = FakeNode("AXWebArea", "Page", at(0, 0))
        page["AXURL"] = URL(string: pebble)
        mac.window["AXChildren"] = [page]
    }
    #expect(await code { _ = try await WindowDesktop(system: mac).look(screenshot: true) } == .blocked)
}

@Test func aPageThatChangesWhileTyping() async throws {
    let field = FakeNode("AXTextField", "Search", at(10, 10))
    let page = FakeNode("AXWebArea", "Page", at(0, 0, 400, 300), [field])
    page["AXURL"] = URL(string: "https://other.example")
    let mac = FakeSystem([page])
    mac.focus(field)
    mac.onEvent = { if $0 == 2 { page["AXURL"] = URL(string: pebble) } }
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    #expect(await code { try await desktop.act(.type("abcdef", ref: "e2"), target) } == .blocked)
    #expect(mac.events.count == 2)
}

@Test func partsOfOtherProcessesAndFilePanels() async {
    let foreign = FakeNode("AXGroup", "Panel", at(0, 0))
    foreign.pid = 99
    let unknown = FakeNode("AXGroup", "Panel", at(0, 0))
    unknown.pid = nil
    let panel = FakeNode("AXSheet", "Open", at(0, 0))
    panel["AXIdentifier"] = "open-panel"
    for node in [foreign, unknown, panel] {
        #expect(await code { _ = try await WindowDesktop(system: FakeSystem([node])).look() } == .blocked)
    }
}

@Test func fieldsThatDoNotSayWhatTheyAreHideTheirValue() async throws {
    let field = FakeNode("AXTextField", "Maybe", at(10, 10), value: "SECRET")
    field["AXSubrole"] = Unreadable()
    let (view, _) = try await WindowDesktop(system: FakeSystem([field])).look()
    #expect(view.elements.map(\.value) == [nil])
    #expect(!field.read.contains("AXValue"))
}

@Test func buttonsArePressedInTheBackground() async throws {
    let button = FakeNode("AXButton", "Seven", at(10, 10), actions: press)
    let mac = FakeSystem([button])
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    try await desktop.act(click("e1"), target)
    try await desktop.act(click(15, 15), target)
    #expect(button.done == press + press)
    #expect(mac.events.isEmpty)
    button["AXEnabled"] = false
    #expect(await code { try await desktop.act(click("e1"), target) } == .failed)
    #expect(await code { try await desktop.act(click("e9"), target) } == .failed)
    #expect(button.done.count == 2)
}

@Test func otherPlacesGetAClickWithANote() async throws {
    let mac = FakeSystem([FakeNode("AXImage", "Map", at(100, 100))])
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    // Moving the window changes nothing.
    let moved = ScreenWindow(id: 1, frame: FakeSystem.frame.offsetBy(dx: 30, dy: 0), title: "Window")
    mac.screenWindows = [moved]
    mac.window["AXPosition"] = moved.frame.origin
    try await desktop.act(.click(.point(x: 5, y: 6), button: .right, count: 1), target)
    #expect(mac.events == [.click(CGPoint(x: 135.5, y: 56.5), moved, .right, number: 1)])
    #expect(try await desktop.plan(click(5, 6), on: target).note != nil)
    mac.inFront = true
    #expect(try await desktop.plan(click(5, 6), on: target).note == nil)
    #expect(await code { _ = try await desktop.plan(click(400, 6), on: target) } == .failed)
}

@Test func aSheetMayCoverAButton() async throws {
    let button = FakeNode("AXButton", "Seven", at(10, 10), actions: press)
    let mac = FakeSystem([button, FakeNode("AXSheet", "Save?", at(0, 0, 200, 200))])
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    try await desktop.act(click(15, 15), target)
    #expect(button.done.isEmpty)
    #expect(mac.events.count == 1)
}

/// What can change between the look and the event.
private let changes: [(String, @Sendable (FakeSystem, FakeNode) -> Void)] = [
    ("the app quit", { mac, _ in mac.process = nil }),
    ("it was started again", { mac, _ in mac.process = .init(pid: 7, bundleID: calculator, launched: .now) }),
    ("the process is another app", { mac, _ in mac.process = .init(pid: 7, bundleID: "x.y", launched: nil) }),
    ("another window is in front", { mac, _ in mac.app["AXFocusedWindow"] = FakeNode("AXWindow", "Other") }),
    ("the window is gone", { mac, _ in mac.screenWindows = [] }),
    (
        "another window has its place",
        { mac, _ in mac.screenWindows = [.init(id: 9, frame: FakeSystem.frame, title: "Window")] }
    ),
    ("the window is hidden", { mac, _ in mac.screenWindows[0].onScreen = false }),
    ("it is minimized", { mac, _ in mac.window["AXMinimized"] = true }),
    ("the two lists no longer mean the same window", { mac, _ in mac.window["AXPosition"] = CGPoint(x: 0, y: 0) }),
    ("the button is now another one", { _, button in button["AXTitle"] = "Delete everything" }),
    ("it moved", { _, button in button["AXPosition"] = CGPoint(x: 300, y: 300) }),
    ("it became something else", { _, button in button["AXRole"] = "AXLink" }),
]

@Test(arguments: changes.indices)
func aChangeIsStaleAndNothingIsSent(_ index: Int) async throws {
    // Before planning, and between planning and sending.
    for early in [true, false] {
        let button = FakeNode("AXButton", "Seven", at(10, 10), actions: press)
        let mac = FakeSystem([button])
        let desktop = WindowDesktop(system: mac)
        let (_, target) = try await desktop.look()
        if early { changes[index].1(mac, button) }
        let result = await code {
            let steps = try await desktop.plan(click("e1"), on: target).steps
            changes[index].1(mac, button)
            for step in steps { try await desktop.send(step, to: target, gate: open) }
        }
        #expect(result == .stale, "\(changes[index].0)")
        #expect(button.done.isEmpty && mac.events.isEmpty, "\(changes[index].0)")
    }
}

@Test func aChangedTitleOrSizeIsStale() async throws {
    let mac = FakeSystem()
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    mac.window["AXTitle"] = "Other document"
    #expect(await code { _ = try await desktop.plan(click(5, 5), on: target) } == .stale)
    mac.window["AXTitle"] = "Window"
    mac.screenWindows = [ScreenWindow(id: 1, frame: at(0, 0, 200, 200), title: "Window")]
    mac.window["AXSize"] = CGSize(width: 200, height: 200)
    #expect(await code { _ = try await desktop.plan(click(5, 5), on: target) } == .stale)
}

@Test func typingFollowsTheFocus() async throws {
    let field = FakeNode("AXTextField", "Name", at(10, 10))
    field.settable = ["AXSelectedText"]
    let mac = FakeSystem([field])
    let desktop = WindowDesktop(system: mac)
    var target = try await desktop.look().1
    #expect(await code { try await desktop.act(.type("x", ref: nil), target) } == .failed)
    // It does not take the keyboard.
    #expect(await code { try await desktop.act(.type("x", ref: "e1"), target) } == .failed)
    field.onSet = { name, _ in if name == "AXFocused" { mac.focus(field) } }
    let text = String(repeating: "0123456789", count: 5)
    try await desktop.act(.type(text, ref: "e1"), target)
    #expect(
        field.done.suffix(3) == [
            "AXSelectedText=\(text.prefix(20))", "AXSelectedText=\(text.prefix(20))", "AXSelectedText=0123456789",
        ])
    // The person clicks somewhere else in the middle.
    target = try await desktop.look().1
    let before = field.done.count
    field.onSet = { _, _ in mac.focus(FakeNode("AXTextField")) }
    #expect(await code { try await desktop.act(.type(text, ref: nil), target) } == .stale)
    #expect(field.done.count == before + 1)
}

@Test func webFieldsGetKeysOneByOne() async throws {
    let field = FakeNode("AXTextField", "Search", at(10, 10))
    field.settable = ["AXSelectedText"]
    let page = FakeNode("AXWebArea", "Page", at(0, 0, 400, 300), [field])
    page["AXURL"] = URL(string: "https://other.example")
    let mac = FakeSystem([page])
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    // In the background only the field itself says that it has the focus.
    field.onSet = { _, _ in field["AXFocused"] = true }
    try await desktop.act(.type("hi\n", ref: "e2"), target)
    #expect(mac.events == [.text("h"), .text("i"), .key(.returnKey)])
}

/// A menu bar with the Apple menu, the app's own and one more.
private func menuBar(_ apple: [FakeNode], _ own: [FakeNode], _ more: [FakeNode]) -> FakeNode {
    let menus = [apple, own, more].map { FakeNode("AXMenuBarItem", nil, .zero, [FakeNode("AXMenu", nil, .zero, $0)]) }
    return FakeNode("AXMenuBar", nil, .zero, menus)
}

private func entry(_ title: String, _ key: String = "", id: String? = nil, below: [FakeNode] = []) -> FakeNode {
    let item = FakeNode(
        "AXMenuItem", title, actions: press, below.isEmpty ? [] : [FakeNode("AXMenu", nil, .zero, below)])
    item["AXMenuItemCmdChar"] = key
    item["AXMenuItemCmdModifiers"] = 0
    item["AXIdentifier"] = id
    return item
}

@Test func shortcutsUseTheMenuButOnlyTheAppsOwn() async throws {
    let (apple, service, new) = (entry("Apple", "k"), entry("Service", "b"), entry("New", "N"))
    let (hidden, deep) = (entry("Flat service", "u", id: "_processRequest:"), entry("Deep", "d"))
    let mac = FakeSystem()
    mac.app["AXMenuBar"] = menuBar(
        [apple], [entry("Services", below: [service])], [new, hidden, entry("More", below: [deep])])
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    try await desktop.act(.key(KeyCombo("cmd+n")), target)
    try await desktop.act(.key(KeyCombo("cmd+d")), target)
    #expect(new.done == press && deep.done == press)
    for foreign in ["cmd+k", "cmd+b", "cmd+u", "cmd+shift+m"] {
        #expect(await code { try await desktop.act(.key(KeyCombo(foreign)), target) } == .unsupported, "\(foreign)")
    }
    #expect(mac.events.isEmpty)
    #expect(apple.done.isEmpty && service.done.isEmpty && hidden.done.isEmpty)
    // On the short list, and in no menu.
    try await desktop.act(.key(KeyCombo("cmd+c")), target)
    #expect(try mac.events == [.key(KeyCombo("cmd+c"))])
}

@Test func aMenuShortcutFollowsTheFocus() async throws {
    let field = FakeNode("AXTextField", "Name", at(10, 10))
    let delete = entry("Delete", "d")
    let mac = FakeSystem([field])
    mac.focus(field)
    mac.app["AXMenuBar"] = menuBar([], [], [delete])
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    let steps = try await desktop.plan(.key(KeyCombo("cmd+d")), on: target).steps
    mac.focus(FakeNode("AXTextField"))
    #expect(await code { try await desktop.send(steps[0], to: target, gate: open) } == .stale)
    #expect(delete.done.isEmpty)
}

@Test func contextMenusDoNotReachOtherApps() async throws {
    let ids = ["cut:", "_processRequest:", "_performStandardShareMenuItem:", "_handleInsertFromPasswordsCommand:"]
    let items = ids.map { id in
        let item = entry(id, id: id)
        item["AXPosition"] = at(10, 10).origin
        item["AXSize"] = at(10, 10).size
        return item
    }
    let desktop = WindowDesktop(system: FakeSystem(items))
    let (_, target) = try await desktop.look()
    try await desktop.act(click("e1"), target)
    for ref in ["e2", "e3", "e4"] {
        #expect(await code { try await desktop.act(click(ref), target) } == .unsupported)
    }
    #expect(items.map(\.done) == [press, [], [], []])
}

@Test func noKeysIntoAnOpenMenu() async throws {
    let field = FakeNode("AXTextField", "Name", at(10, 10))
    let mac = FakeSystem([field])
    mac.focus(field)
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    mac.screenWindows.append(ScreenWindow(id: 5, frame: at(0, 0), title: "", isMenu: true))
    for act in try [Act.key(.returnKey), .type("x", ref: nil), .key(KeyCombo("cmd+c"))] {
        #expect(await code { try await desktop.act(act, target) } == .failed)
    }
    #expect(mac.events.isEmpty)
    try await desktop.act(.key(.escape), target)
    #expect(mac.events == [.key(.escape)])
}

@Test func aTabIsRefusedBeforeAnythingIsTyped() async throws {
    let field = FakeNode("AXTextField", "Password", at(10, 10), subrole: "AXSecureTextField")
    let mac = FakeSystem([field])
    mac.focus(field)
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    #expect(await code { try await desktop.act(.type("a\tb", ref: "e1"), target) } == .failed)
    #expect(mac.events.isEmpty)
}

@Test func theGateIsAskedBeforeEveryKindOfEvent() async throws {
    let button = FakeNode("AXButton", "Seven", at(10, 10), actions: press + [kAXShowMenuAction])
    let field = FakeNode("AXTextField", "Name", at(10, 50))
    field.settable = ["AXSelectedText"]
    let mac = FakeSystem([button, field])
    mac.focus(field)
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    let closed: Gate = { _ in throw DeviceError(.stopped, "") }
    let acts: [Act] = [
        click("e1"), .click(.ref("e1"), button: .right, count: 1), .click(.ref("e1"), button: .left, count: 2),
        click("e2"), .type("x", ref: "e2"), .key(.returnKey), .scroll(ref: nil, .down, amount: 1),
    ]
    for act in acts {
        #expect(await code { try await desktop.act(act, target, gate: closed) } == .stopped, "\(act)")
    }
    #expect(mac.events.isEmpty && button.done.isEmpty && field.done.isEmpty)
}

@Test func scrollingIsOneEventPerNotch() async throws {
    let mac = FakeSystem()
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    try await desktop.act(.scroll(ref: nil, .down, amount: 4), target)
    #expect(mac.events.count == 4)
}
