import ApplicationServices
import Testing

@testable import PebbleControl

/// The decisions in the macOS layer, on data made here: nothing asks the Mac.

@Test func whenTheScreenCountsAsLocked() {
    let here = "kCGSSessionOnConsoleKey"
    let locked = "CGSSessionScreenIsLocked"
    #expect(!RealMac.isLocked([here: true]))
    #expect(!RealMac.isLocked([here: true, locked: false]))
    #expect(RealMac.isLocked([here: true, locked: true]))
    #expect(RealMac.isLocked([here: true, locked: "?"]))
    // Another user is at the screen, or it cannot be told.
    #expect(RealMac.isLocked([here: false]))
    #expect(RealMac.isLocked([:]))
    #expect(RealMac.isLocked(nil))
}

@Test func hiddenWindowsAreListedToo() {
    #expect(!RealMac.windowOptions.contains(.optionOnScreenOnly))
    func info(_ id: Int, pid: Int, _ more: [String: Any] = [:]) -> [String: Any] {
        let bounds = ["X": 1, "Y": 2, "Width": 3, "Height": 4] as NSDictionary
        // Numbers come from macOS as NSNumber, not Int.
        let numbers = ["kCGWindowOwnerPID": NSNumber(value: pid), "kCGWindowNumber": NSNumber(value: id)]
        return (numbers as [String: Any]).merging(["kCGWindowBounds": bounds]) { $1 }.merging(more) { $1 }
    }
    let menu = Int(CGWindowLevelForKey(.popUpMenuWindow))
    let frame = CGRect(x: 1, y: 2, width: 3, height: 4)
    let windows = RealMac.windows(
        of: 7,
        in: [
            info(1, pid: 7, ["kCGWindowName": "One", "kCGWindowIsOnscreen": true, "kCGWindowLayer": 0]),
            info(2, pid: 7), info(3, pid: 8), info(4, pid: 7, ["kCGWindowLayer": menu, "kCGWindowIsOnscreen": true]),
        ])
    #expect(
        windows == [
            ScreenWindow(id: 1, frame: frame, title: "One"),
            ScreenWindow(id: 2, frame: frame, title: nil, onScreen: false),
            ScreenWindow(id: 4, frame: frame, title: nil, isMenu: true),
        ])
}

@Test func onlyTheAppsOwnWindowIsPhotographed() {
    let windows: [(id: CGWindowID, owner: pid_t?)] = [(1, 7), (2, 8), (3, nil)]
    func pick(_ id: CGWindowID) -> CGWindowID? { RealMac.pick(id, ownedBy: 7, from: windows) { $0 }?.id }
    #expect(pick(1) == 1)
    #expect(pick(2) == nil)
    #expect(pick(3) == nil)
    #expect(pick(4) == nil)
}

@Test func whatCannotBeReadIsNotMissing() throws {
    func error(_ error: AXError) throws -> Any? {
        var error = error
        return AXNode.convert(try #require(AXValueCreate(.axError, &error)))
    }
    #expect(try error(.noValue) == nil)
    #expect(try error(.attributeUnsupported) == nil)
    #expect(try error(.cannotComplete) is Unreadable)
    #expect(try error(.failure) is Unreadable)
    #expect(AXNode.convert(kCFNull) == nil)
    #expect(AXNode.convert("text" as CFString) as? String == "text")
    var point = CGPoint(x: 1, y: 2)
    #expect(AXNode.convert(try #require(AXValueCreate(.cgPoint, &point))) as? CGPoint == point)
    // A list with a part that is no element is not a shorter list.
    let node = AXUIElementCreateApplication(1)
    #expect((AXNode.convert([node] as CFArray) as? [AXNode])?.count == 1)
    #expect(AXNode.convert([node, "?" as CFString] as CFArray) is Unreadable)
}

@Test func appsOpenInTheBackground() {
    #expect(!RealMac.inBackground.activates)
    #expect(!RealMac.inBackground.addsToRecentItems)
    #expect(!RealMac.inBackground.createsNewApplicationInstance)
}

@Test func onlyTheAppThatWasMeantIsOpened() {
    let place = URL(filePath: "/System/Applications/Calculator.app")
    #expect(RealMac.isApp("com.apple.calculator", at: place))
    #expect(RealMac.isApp("com.apple.Calculator", at: place))
    #expect(!RealMac.isApp("com.apple.TextEdit", at: place))
    #expect(!RealMac.isApp("com.apple.calculator", at: URL(filePath: "/nowhere/Calculator.app")))
}
