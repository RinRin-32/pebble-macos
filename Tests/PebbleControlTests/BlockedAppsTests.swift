import Testing

@testable import PebbleControl

@Test(arguments: [
    "com.apple.Terminal", "COM.APPLE.TERMINAL", "com.1password.1password", "me.proton.pass.electron",
    "io.github.rinrin32.pebble", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.apple.dt.Xcode",
    "dev.zed.Zed", "com.raycast.macos", "com.runningwithcrayons.Alfred", "com.apple.ScreenSharing",
    "com.parallels.desktop.console", "dev.warp.Warp-Preview", "co.zeit.hyper",
    "com.stairways.keyboardmaestro.engine", "com.hegenberg.BetterTouchTool", "in.sinew.Enpass-Desktop",
    "com.apple.iphonesimulator", "com.apple.dt.Devices", "com.apple.AccessibilityInspector",
])
func blocked(_ id: String) { #expect(BlockedApps.contains(id)) }

@Test(arguments: ["com.apple.Notes", "com.apple.calculator"])
func notBlocked(_ id: String) { #expect(!BlockedApps.contains(id)) }

/// Ids are compared in lower case, so an entry with a capital would never match.
@Test func entriesAreLowerCase() {
    #expect(BlockedApps.exact.union(BlockedApps.prefixes).allSatisfy { $0 == $0.lowercased() })
}
