import Foundation
import Testing

@testable import PebbleApp

@MainActor
struct SystemPermissionsTests {
    final class MacOS { var granted: Set<SystemPermissions.Kind> = [] }
    let macOS = MacOS()
    let store = MemoryDefaults()

    func make() -> SystemPermissions {
        SystemPermissions(store: store) { [macOS] in macOS.granted.contains($0) }
    }

    @Test func saysWhatIsMissing() {
        let permissions = make()
        #expect(permissions.warning == "macOS does not allow Accessibility and Screen Recording yet")
        macOS.granted = [.accessibility]
        permissions.refresh()
        #expect(permissions.warning == "macOS does not allow Screen Recording yet")
        macOS.granted = [.accessibility, .screen]
        permissions.refresh()
        #expect(permissions.warning == nil)
    }

    /// Nobody was in System Settings yet, so there is nothing to repair.
    @Test func noHelpBeforeTheFirstTry() {
        #expect(make().help(.accessibility) == nil && make().help(.screen) == nil)
    }

    @Test func helpsWhenAskingChangedNothing() {
        let permissions = make()
        permissions.expect(.accessibility)
        #expect(permissions.help(.accessibility)?.contains("remove it with “−”") == true)
        #expect(permissions.help(.screen) == nil)
        // Also after quitting, which Screen Recording needs.
        #expect(make().help(.accessibility) != nil)
        macOS.granted = [.accessibility]
        permissions.refresh()
        #expect(permissions.help(.accessibility) == nil)
    }

    /// A new build with another signature: allowed before, not any more.
    @Test func helpsWhenANewBuildDoesNotCount() {
        macOS.granted = [.accessibility, .screen]
        #expect(make().missing.isEmpty)
        macOS.granted = []
        let newBuild = make()
        #expect(newBuild.help(.accessibility) != nil)
        #expect(newBuild.help(.screen)?.contains("Quit and open pebble again") == true)
    }
}

@Test func theMenuBarShowsWhatIsMissing() {
    let missing = "macOS does not allow Accessibility yet"
    let look = MenuBarLook(isActive: false, isOn: true, missing: missing)
    #expect(look.warning == missing && look.label.contains(missing))
    #expect(look.symbol != MenuBarLook(isActive: false).symbol)
    // Off: nothing to warn about. Active: that is what has to be seen.
    #expect(MenuBarLook(isActive: false, isOn: false, missing: missing) == MenuBarLook(isActive: false))
    #expect(MenuBarLook(isActive: true, missing: missing).symbol == MenuBarLook(isActive: true).symbol)
}
