import AppKit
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
