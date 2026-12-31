import ApplicationServices
import PebbleProtocol
import Testing

@testable import PebbleControl

private let pebble = "https://pebble.example"
private let press = [kAXPressAction as String]
private let pass: Gate = { try $0() }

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
    fileprivate func act(_ act: Act, _ target: Target, gate: Gate = pass) async throws {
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
    #expect(await code { try await desktop.send(steps[0], to: target, gate: pass) } == .blocked)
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

/// As "Mode" in Calculator.
@Test func aButtonWithoutASubroleHidesItsValue() async throws {
    let inside = FakeNode("AXStaticText", nil, at(12, 12), value: "SECRET")
    let mode = FakeNode("AXButton", "Mode", at(10, 10), value: "SECRET", actions: press, [inside])
    let nameless = FakeNode("AXButton", nil, at(60, 60), value: "SECRET", actions: press)
    for button in [mode, nameless] { button["AXSubrole"] = Unreadable() }
    let desktop = WindowDesktop(system: FakeSystem([mode, nameless]))
    let (view, target) = try await desktop.look()
    #expect(view.elements.map(\.role) == ["button", "button"])
    #expect(view.elements.map(\.value) == [nil, nil])
    // Also not as the label on the card.
    for ref in ["e1", "e2"] {
        let plan = try await desktop.plan(.click(.ref(ref), button: .left, count: 1), on: target)
        #expect(plan.facts.parts.first?.secure == false && plan.facts.parts.first?.label.contains("SECRET") == false)
    }
    #expect([mode, nameless, inside].allSatisfy { !$0.read.contains("AXValue") })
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
            for step in steps { try await desktop.send(step, to: target, gate: pass) }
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
    #expect(await code { try await desktop.send(steps[0], to: target, gate: pass) } == .stale)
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

private func webPage(_ address: String, _ children: [FakeNode] = []) -> FakeNode {
    let page = FakeNode("AXWebArea", "Page", at(0, 0, 400, 300), children)
    page["AXURL"] = URL(string: address)
    return page
}

@Test(arguments: [
    "AXMenuItem", "AXTextField", "AXImage", "AXStaticText", "AXScrollBar", "AXSlider", "AXButton", "AXGroup",
])
func pebbleBelowAnyElement(_ role: String) async {
    let page = webPage(pebble, [FakeNode("AXButton", "Approve", at(10, 10), actions: press)])
    let mac = FakeSystem([FakeNode(role, "Holder", at(0, 0, 400, 300), [page])])
    #expect(await code { _ = try await WindowDesktop(system: mac).look() } == .blocked)
}

@Test func aPageThatAppearsWhileReading() async {
    let mac = FakeSystem()
    let label = FakeNode("AXButton", "Label", at(10, 10))
    // Values are read after the first search.
    label.onRead = { names in
        if names.contains("AXValue") { mac.window["AXChildren"] = [label, webPage(pebble)] }
    }
    mac.window["AXChildren"] = [label]
    #expect(await code { _ = try await WindowDesktop(system: mac).look() } == .blocked)
}

@Test func aPageOnlyTheReaderMet() async {
    let mac = FakeSystem()
    let page = webPage("https://other.example", [FakeNode("AXButton", "Go", at(10, 10))])
    let label = FakeNode("AXButton", "Label", at(10, 10))
    label.onRead = { if $0.contains("AXValue") { mac.window["AXChildren"] = [label] } }
    // There for the reader, gone for the search after it.
    mac.window["AXChildren"] = [page, label]
    #expect(await code { _ = try await WindowDesktop(system: mac).look() } == .stale)
}

@Test func theWindowChangesWhileThePictureIsTaken() async {
    let mac = FakeSystem()
    mac.onPicture = { mac.app["AXFocusedWindow"] = FakeNode("AXWindow", "Other") }
    #expect(await code { _ = try await WindowDesktop(system: mac).look(screenshot: true) } == .stale)
}

@Test func whatChangesDuringTheSearchStopsTheClick() async throws {
    for change in 0..<2 {
        let map = FakeNode("AXImage", "Map", at(100, 100))
        let slow = FakeNode("AXGroup", nil, at(0, 0))
        let mac = FakeSystem([map, slow])
        let desktop = WindowDesktop(system: mac)
        let (_, target) = try await desktop.look()
        let steps = try await desktop.plan(click("e1"), on: target).steps
        // Only the search reads this element.
        slow.onRead = { _ in
            if change == 0 { map["AXTitle"] = "Delete" } else { mac.app["AXFocusedWindow"] = FakeNode("AXWindow") }
        }
        #expect(await code { try await desktop.send(steps[0], to: target, gate: pass) } == .stale)
        #expect(mac.events.isEmpty)
    }
}

@Test func developerToolsStayClosed() async throws {
    for address in ["devtools://devtools/bundled/inspector.html", "chrome-devtools://devtools/x"] {
        let mac = FakeSystem([webPage(address)])
        #expect(await code { _ = try await WindowDesktop(system: mac).look() } == .blocked)
    }
    let titles = ["Toggle Developer Tools", "Inspect Element", "開発者ツールを切り替える", "要素の詳細を表示"]
    var items = titles.map { entry($0) }
    items.append(entry("Something", id: "WKMenuItemIdentifierInspectElement"))
    let shortcut = entry("Etwas", "i")
    shortcut["AXMenuItemCmdModifiers"] = 2
    items.append(shortcut)
    items.append(entry("Inspector of schools"))
    for item in items {
        item["AXPosition"] = at(10, 10).origin
        item["AXSize"] = at(10, 10).size
    }
    let desktop = WindowDesktop(system: FakeSystem(items))
    let (_, target) = try await desktop.look()
    for number in 1..<items.count {
        #expect(await code { try await desktop.act(click("e\(number)"), target) } == .unsupported, "\(number)")
    }
    try await desktop.act(click("e\(items.count)"), target)
    #expect(items.map(\.done.count) == [0, 0, 0, 0, 0, 0, 1])
}

@Test func noClicksOrScrollsUnderAnOpenMenu() async throws {
    let mac = FakeSystem()
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    mac.screenWindows.append(ScreenWindow(id: 5, frame: at(0, 0), title: "", isMenu: true))
    for act in [click(5, 5), .scroll(ref: nil, .down, amount: 1)] {
        #expect(await code { try await desktop.act(act, target) } == .failed)
    }
    #expect(mac.events.isEmpty)
}

@Test func anotherLookDoesNotChangeThePagesOfThisOne() async throws {
    let field = FakeNode("AXTextField", "Search", at(10, 10))
    let page = webPage("https://other.example", [field])
    let mac = FakeSystem([page])
    mac.focus(field)
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    let steps = try await desktop.plan(.type("a", ref: "e2"), on: target).steps
    mac.window["AXChildren"] = [FakeNode]()
    _ = try await desktop.look()
    page["AXURL"] = URL(string: pebble)
    #expect(await code { try await desktop.send(steps[0], to: target, gate: pass) } == .blocked)
    #expect(mac.events.isEmpty)
}

@Test func openingAnApp() async {
    let mac = FakeSystem()
    let desktop = WindowDesktop(system: mac)
    #expect(await code { try await desktop.open(calculator) { _ in throw DeviceError(.stopped, "") } } == .stopped)
    #expect(mac.opened.isEmpty)
    #expect(await code { try await desktop.open(calculator, gate: pass) } == nil)
    #expect(mac.opened == [calculator])
    mac.installed = false
    #expect(await code { try await desktop.open(calculator, gate: pass) } == .failed)
}

@Test func aMenuEntryThatChangesBeforeItIsUsed() async throws {
    let new = entry("New", "N")
    let mac = FakeSystem()
    mac.app["AXMenuBar"] = menuBar([], [], [new])
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    let steps = try await desktop.plan(.key(KeyCombo("cmd+n")), on: target).steps
    new["AXTitle"] = "Toggle Developer Tools"
    #expect(await code { try await desktop.send(steps[0], to: target, gate: pass) } == .unsupported)
    #expect(new.done.isEmpty)
}

// MARK: What an act would touch

private func facts(_ act: Act, _ mac: FakeSystem, change: () -> Void = {}) async throws -> Facts {
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    change()
    return try await desktop.plan(act, on: target).facts
}

@Test func factsOfAClick() async throws {
    let text = FakeNode("AXStaticText", nil, at(12, 12, 10, 8), value: "Send")
    let button = FakeNode("AXButton", "Go", at(10, 10), actions: press)
    let mac = FakeSystem([button, text])
    var found = try await facts(click("e1"), mac)
    #expect(found == Facts(window: "Window", parts: [.init(role: "AXButton", label: "Go")]))
    // The plain text on the button is what is hit first, the button counts too.
    found = try await facts(click("e2"), mac)
    #expect(
        found.parts == [.init(role: "AXStaticText", label: "Send"), .init(role: "AXButton", label: "Go")])
    #expect(try await facts(click(200, 200), mac).parts.isEmpty)
}

@Test func whatAppearedSinceTheLookCounts() async throws {
    let picture = FakeNode("AXImage", "Map", at(100, 100))
    let mac = FakeSystem([picture])
    let buy = FakeNode("AXButton", "Buy", at(100, 100, 30, 10), subrole: "AXToggle")
    let found = try await facts(click(105, 103), mac) { mac.window["AXChildren"] = [picture, buy] }
    #expect(found.parts.first?.label == "Buy")
}

@Test func dialogsAreNoticed() async throws {
    let button = FakeNode("AXButton", "Go", at(10, 10), actions: press)
    for box in [
        FakeNode("AXSheet", nil, at(0, 0, 200, 100), [button]),
        FakeNode("AXGroup", nil, at(0, 0, 200, 100), subrole: "AXApplicationDialog", [button]),
    ] {
        let found = try await facts(click("e1"), FakeSystem([box]))
        #expect(found.dialog && found.parts.first?.inDialog == true)
    }
    let mac = FakeSystem([button])
    mac.window["AXSubrole"] = "AXDialog"
    mac.window["AXDefaultButton"] = button
    let found = try await facts(.key(KeyCombo("return")), mac)
    #expect(found.dialog && found.defaultButton == "Go")
    mac.window["AXSubrole"] = nil
    #expect(try await !facts(click("e1"), mac).dialog)
    mac.window["AXModal"] = true
    #expect(try await facts(click("e1"), mac).dialog)
}

@Test func factsOfKeysAndText() async throws {
    let field = FakeNode("AXTextField", "To", at(10, 10), value: "typed")
    let secret = FakeNode("AXTextField", "Password", at(10, 60), value: "x", subrole: "AXSecureTextField")
    let mac = FakeSystem([field, secret])
    mac.focus(field)
    #expect(
        try await facts(.key(KeyCombo("return")), mac).parts == [.init(role: "AXTextField", label: "To", selected: 5)])
    #expect(try await facts(.type("a", ref: "e2"), mac).parts.first?.secure == true)
    // What is typed is not a label.
    field["AXTitle"] = nil
    #expect(try await facts(.type("a", ref: nil), mac).parts == [.init(role: "AXTextField", label: "", selected: 5)])
    mac.app["AXMenuBar"] = menuBar([], [], [entry("Send", "N")])
    #expect(try await facts(.key(KeyCombo("cmd+n")), mac).menu == "Send")
    mac.window["AXChildren"] = [webPage("https://other.example", [field]), secret]
    let found = try await facts(.key(KeyCombo("return")), mac)
    #expect(found.pages && found.parts.first?.inPage == true)
}

@Test func aPointInAWindowThatWasNotReadCompletely() async throws {
    let image = FakeNode("AXImage", "Map", at(100, 100))
    let many = (0..<Reading.maxElements).map { FakeNode("AXStaticText", "\($0)", at(0, 0)) }
    // Something that was left out could lie there.
    #expect(try await facts(click(105, 105), FakeSystem([image] + many)).parts.isEmpty)
    #expect(try await facts(click(105, 105), FakeSystem([image])).parts.first?.label == "Map")
    #expect(try await facts(click("e1"), FakeSystem([image] + many)).parts.first?.label == "Map")
}

@Test func theSignerOfTheProcess() async throws {
    let mac = FakeSystem()
    let desktop = WindowDesktop(system: mac)
    let (_, target) = try await desktop.look()
    #expect(await desktop.signer(of: target) == team)
    #expect(await desktop.signer(of: calculator) == team)
    // Asked once per process, and again for another one with the same number.
    #expect(mac.askedForSigner == 1)
    mac.process = MacProcess(pid: 7, bundleID: calculator, launched: .now)
    mac.signers = [7: "team:OTHER"]
    #expect(await desktop.signer(of: calculator) == "team:OTHER")
    // Not running: the file counts.
    mac.process = nil
    #expect(await desktop.signer(of: calculator) == "file")
}

@Test func factsAboutListsTabsAndSearch() async throws {
    let text = FakeNode("AXStaticText", nil, at(10, 10), value: "Groceries")
    let row = FakeNode("AXRow", nil, at(0, 0, 200, 40), [FakeNode("AXCell", nil, at(0, 0, 200, 40), [text])])
    let tab = FakeNode("AXRadioButton", "General", at(10, 60), subrole: "AXTabButton", actions: press)
    let search = FakeNode("AXTextField", "Find", at(10, 100), subrole: "AXSearchField")
    let mac = FakeSystem([FakeNode("AXTable", nil, at(0, 0, 200, 40), [row]), tab, search])
    #expect(
        try await facts(click("e1"), mac).parts == [.init(role: "AXStaticText", label: "Groceries", inRow: true)])
    #expect(try await facts(click("e2"), mac).parts.first?.isTab == true)
    mac.focus(search)
    #expect(try await facts(.key(KeyCombo("return")), mac).parts.first?.isSearch == true)
}

@Test func whetherTextGoesOutAsKeys() async throws {
    let area = FakeNode("AXTextArea", "Note", at(10, 10))
    let mac = FakeSystem([area])
    mac.focus(area)
    #expect(try await facts(.type("a", ref: "e1"), mac).asKeys)
    area.settable = ["AXSelectedText"]
    #expect(try await !facts(.type("a", ref: "e1"), mac).asKeys)
}

@Test func howMuchTypingWouldReplace() async throws {
    let field = FakeNode("AXTextField", "To", at(10, 10), value: "twelve chars")
    let area = FakeNode("AXTextArea", "Note", at(10, 60), value: "twelve chars")
    let mac = FakeSystem([field, area])
    func selected(_ act: Act) async throws -> Int?? { try await facts(act, mac).parts.first?.selected }
    let key = Act.key(try KeyCombo("a"))
    for node in [field, area] {
        mac.focus(node)
        // Without a selection to read, it could be all of it.
        node["AXSelectedTextRange"] = nil
        #expect(try await selected(key) == 12)
        node["AXNumberOfCharacters"] = 300
        #expect(try await selected(key) == 300)
        node["AXSelectedTextRange"] = CFRange(location: 4, length: 3)
        #expect(try await selected(key) == 3)
        #expect(try await selected(.type("a", ref: nil)) == 3)
    }
    // A field of one line marks everything when it gets the keyboard, an area does not.
    #expect(try await selected(.type("a", ref: "e1")) == 300)
    mac.focus(field)
    #expect(try await selected(.type("a", ref: "e1")) == 3)
    #expect(try await selected(.type("a", ref: "e2")) == 3)
    for name in ["AXSelectedTextRange", "AXNumberOfCharacters", "AXValue"] { field[name] = nil }
    #expect(try await selected(key) == .some(nil))
}

@Test func aRangeIsReadFromTheMac() throws {
    var range = CFRange(location: 2, length: 7)
    let value = try #require(AXValueCreate(.cfRange, &range))
    #expect((AXNode.convert(value) as? CFRange)?.length == 7)
}

@Test func theButtonsOfADialog() async throws {
    let (close, cancel) = (FakeNode("AXButton", "Close", at(10, 10)), FakeNode("AXButton", "Cancel", at(10, 60)))
    let back = FakeNode("AXButton", "Back", at(10, 100))
    let sheet = FakeNode("AXSheet", nil, at(0, 0, 200, 90), [close, cancel])
    // Not the title bar, and not the text.
    let red = FakeNode("AXButton", "close button", at(0, 0), subrole: "AXCloseButton")
    let zoom = FakeNode("AXButton", "zoom button", at(20, 0), subrole: "AXFullScreenButton")
    let text = FakeNode("AXStaticText", "Close it?", at(10, 30))
    let mac = FakeSystem([sheet, back])
    #expect(try await facts(.key(KeyCombo("tab")), mac).dialogButtons == ["Cancel", "Close"])
    // A window can be a dialog without saying so.
    mac.window["AXChildren"] = [close, cancel, red, zoom, text]
    #expect(try await facts(.key(KeyCombo("tab")), mac).dialogButtons == [])
    mac.window["AXModal"] = true
    let found = try await facts(click("e1"), mac)
    #expect(found.dialogButtons == ["Cancel", "Close"] && found.parts.first?.inDialog == true)
    mac.window["AXChildren"] = (0..<Reading.maxElements).map { FakeNode("AXStaticText", "\($0)", at(0, 0)) } + [cancel]
    #expect(try await facts(.key(KeyCombo("tab")), mac).dialogButtons == nil)
}

@Test func aSheetBehindALongList() async throws {
    let many = (0..<Reading.maxElements).map { FakeNode("AXStaticText", "\($0)", at(0, 0)) }
    let sheet = FakeNode("AXSheet", nil, at(0, 0, 200, 90), [FakeNode("AXButton", "Go", at(10, 10))])
    let mac = FakeSystem(many)
    let key = Act.key(try KeyCombo("tab"))
    #expect(try await !facts(key, mac).dialog)
    mac.window["AXChildren"] = many + [sheet]
    let found = try await facts(key, mac)
    #expect(found.dialog && found.dialogButtons == nil)
}
