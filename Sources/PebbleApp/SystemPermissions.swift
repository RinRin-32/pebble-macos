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
    /// Asked for or granted before. If one of these is missing, System Settings
    /// may show it as allowed all the same: for a build with another signature.
    private(set) var expected: Set<Kind>
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private let check: @MainActor (Kind) -> Bool

    init(store: UserDefaults = .standard, check: @escaping @MainActor (Kind) -> Bool = SystemPermissions.ask) {
        self.store = store
        self.check = check
        expected = Set(Kind.allCases.filter { store.bool(forKey: Self.key($0)) })
        refresh()
        // macOS sends no notice of a change.
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func isGranted(_ kind: Kind) -> Bool { kind == .screen ? screen : accessibility }

    var missing: [Kind] { Kind.allCases.filter { !isGranted($0) } }

    /// For the menu bar and Settings. Nil when nothing is missing.
    var warning: String? {
        missing.isEmpty
            ? nil
            : "macOS does not allow \(missing.map(\.rawValue).formatted(.list(type: .and).locale(Self.english))) yet"
    }

    /// What to do when the switch in System Settings is on and does nothing.
    func help(_ kind: Kind) -> String? {
        guard expected.contains(kind), !isGranted(kind) else { return nil }
        let first = kind == .screen ? "Just switched on? Quit and open pebble again. " : ""
        return first + "On in System Settings, but not here? Then it counts for an older version of pebble. "
            + "Select pebble in that list, remove it with “−”, and add it again with “+”."
    }

    private static let english = Locale(identifier: "en")
    private static func key(_ kind: Kind) -> String { "expected.\(kind == .screen ? "screen" : "accessibility")" }

    func expect(_ kind: Kind) {
        guard expected.insert(kind).inserted else { return }
        store.set(true, forKey: Self.key(kind))
    }

    /// Only looks, does not show a question.
    static func ask(_ kind: Kind) -> Bool {
        kind == .screen ? CGPreflightScreenCaptureAccess() : AXIsProcessTrusted()
    }

    func refresh() {
        let accessibility = check(.accessibility)
        let screen = check(.screen)
        if accessibility != self.accessibility { self.accessibility = accessibility }
        if screen != self.screen { self.screen = screen }
        for kind in Kind.allCases where isGranted(kind) { expect(kind) }
    }

    /// Puts this app in the list of System Settings and shows that page.
    func openSettings(_ kind: Kind) {
        expect(kind)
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
