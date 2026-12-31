import AppKit
import ApplicationServices
import Observation

/// State of the two macOS permissions. Only the person can grant them.
@MainActor @Observable
final class SystemPermissions {
    enum Kind: String, CaseIterable, Identifiable {
        case accessibility = "Accessibility"
        case screen = "Screen Recording"
        var id: Self { self }
        var purpose: String {
            switch self {
            case .accessibility: "Read and use the window of an allowed app."
            case .screen: "Take a picture of the window of an allowed app."
            }
        }
    }

    private(set) var accessibility = false
    private(set) var screen = false
    @ObservationIgnored private var timer: Timer?

    init() {
        refresh()
        // macOS sends no notice of a change.
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func isGranted(_ kind: Kind) -> Bool { kind == .screen ? screen : accessibility }

    private func refresh() {
        let accessibility = AXIsProcessTrusted()
        let screen = CGPreflightScreenCaptureAccess()
        if accessibility != self.accessibility { self.accessibility = accessibility }
        if screen != self.screen { self.screen = screen }
    }

    /// Puts this app in the list of System Settings and shows that page.
    func openSettings(_ kind: Kind) {
        let page: String
        switch kind {
        case .accessibility:
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            page = "Privacy_Accessibility"
        case .screen:
            _ = CGRequestScreenCaptureAccess()
            page = "Privacy_ScreenCapture"
        }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)")!)
    }
}
