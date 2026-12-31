import AppKit
import SwiftUI
import Testing

@testable import PebbleApp

@MainActor @Test func aTypedAddressIsForgottenWhenTheWindowCloses() {
    func window() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }
    let (settings, other, typed) = (window(), window(), TypedAddress())
    typed.forget(whenCloses: settings)
    typed.text = "https://not.saved.example"
    other.close()
    #expect(typed.text != nil)
    settings.close()
    #expect(typed.text == nil)
}

@MainActor @Test func arrowKeysChangeTheSection() async throws {
    let preferences = Preferences(store: MemoryDefaults())
    let computer = ComputerUse(preferences: preferences, authenticator: FakeTouch())
    var titles: [String] = []
    let view = SettingsView(
        preferences: preferences, computer: computer,
        entries: Entries(store: FakeStore(), defaults: MemoryDefaults()),
        connection: DeviceConnection(
            computer: computer, deviceID: "d", name: "Mac", appVersion: "1",
            status: .init(
                computerIsOn: false, screen: true, accessibility: true, approves: true, entries: Access(), granted: [])),
        permissions: SystemPermissions(store: MemoryDefaults(), check: { _ in true }), hasStopKey: true,
        typedAddress: TypedAddress(), saveAddress: { _ in }, showTitle: { titles.append($0) })
    // Never shown.
    let window = NSWindow(contentViewController: NSHostingController(rootView: view))
    window.isReleasedWhenClosed = false
    defer { window.close() }

    func list(in view: NSView) -> NSTableView? {
        view as? NSTableView ?? view.subviews.lazy.compactMap(list).first
    }
    #expect(await eventually { window.contentView.flatMap(list)?.selectedRow == 0 })
    let sections = try #require(window.contentView.flatMap(list))
    func press(_ arrow: Int, code: UInt16) throws {
        let key = String(UnicodeScalar(UInt32(arrow))!)
        sections.keyDown(
            with: try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: key,
                    charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)))
    }
    try press(NSDownArrowFunctionKey, code: 125)
    try #require(await eventually { titles == ["Computer use"] })
    try press(NSDownArrowFunctionKey, code: 125)
    try #require(await eventually { titles.last == "Apps" })
    try press(NSUpArrowFunctionKey, code: 126)
    try #require(await eventually { titles == ["Computer use", "Apps", "Computer use"] })
}
