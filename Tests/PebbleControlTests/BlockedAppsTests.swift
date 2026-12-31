import Testing

@testable import PebbleControl

@Test(arguments: ["com.apple.Terminal", "COM.APPLE.TERMINAL", "com.1password.1password", "me.proton.pass.electron"])
func blocked(_ id: String) { #expect(BlockedApps.contains(id)) }

@Test(arguments: ["com.apple.Notes", "com.apple.calculator"])
func notBlocked(_ id: String) { #expect(!BlockedApps.contains(id)) }
