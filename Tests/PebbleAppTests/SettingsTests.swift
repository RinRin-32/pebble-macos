import Testing

@testable import PebbleApp

@Test func arrowKeysStayInTheListOfSections() {
    #expect(SettingsSection.general.moved(by: 1) == .computer)
    #expect(SettingsSection.general.moved(by: -1) == .general)
    #expect(SettingsSection.entries.moved(by: 1) == .entries)
}
