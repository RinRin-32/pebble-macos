import AppKit
import SwiftUI
import Testing

@testable import PebbleApp

private func hex(_ color: NSColor, _ look: NSAppearance.Name) throws -> Int {
    var found: NSColor?
    try #require(NSAppearance(named: look)).performAsCurrentDrawingAppearance { found = color.usingColorSpace(.sRGB) }
    let color = try #require(found)
    return [color.redComponent, color.greenComponent, color.blueComponent]
        .reduce(0) { $0 << 8 | Int(($1 * 255).rounded()) }
}

/// The system writes white on it, as in the "OK" of a dialog.
@Test func theBundleHasTheSameAccent() throws {
    struct Set: Decodable {
        struct Entry: Decodable {
            struct Color: Decodable { let components: [String: String] }
            struct Appearance: Decodable { let value: String }
            let color: Color
            let appearances: [Appearance]?
        }
        let colors: [Entry]
    }
    let scripts = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../scripts").standardized
    let info = try PropertyListSerialization.propertyList(
        from: Data(contentsOf: scripts.appending(path: "Info.plist")), format: nil)
    let name = try #require((info as? [String: Any])?["NSAccentColorName"] as? String)
    let file = scripts.appending(path: "Assets.xcassets/\(name).colorset/Contents.json")
    let colors = try JSONDecoder().decode(Set.self, from: Data(contentsOf: file)).colors
    #expect(colors.count == 2)
    for entry in colors {
        let parts = entry.color.components
        let value = ["red", "green", "blue"].reduce(0) {
            $0 << 8 | (Int(parts[$1]?.dropFirst(2) ?? "", radix: 16) ?? -1)
        }
        #expect(try value == hex(NSColor(Color.mossFill), entry.appearances == nil ? .aqua : .darkAqua))
    }
}

/// The accent the person picked for the Mac stays as it is, and what was given at
/// the start of the app counts further.
@Test func theOwnAccentIsOnlyForThisProcess() {
    let defaults = UserDefaults()
    defaults.setVolatileDomain(["given": "yes"], forName: UserDefaults.argumentDomain)
    let before = defaults.persistentDomain(forName: UserDefaults.globalDomain)?["AppleAccentColor"] as? Int
    useOwnAccent(defaults)
    #expect(defaults.integer(forKey: "AppleAccentColor") == -2)
    #expect(defaults.string(forKey: "AppleHighlightColor") == "")
    #expect(defaults.string(forKey: "given") == "yes")
    #expect(defaults.persistentDomain(forName: UserDefaults.globalDomain)?["AppleAccentColor"] as? Int == before)
}

@Test func theBarAroundAPage() throws {
    #expect(PageLook(page: .hex(0x0E1013))?.bar == 0x15181C)
    #expect(PageLook(page: .hex(0x0E1013))?.isDark == true)
    #expect(PageLook(page: .hex(0xF7F7F4))?.bar == 0xFFFFFF)
    #expect(PageLook(page: .hex(0xF7F7F4))?.isDark == false)
    // A sign-in page of somebody else keeps its own colour.
    #expect(PageLook(page: .hex(0x203040))?.bar == 0x203040)
    #expect(PageLook(page: .clear) == nil)
    #expect(try hex(.page, .aqua) == 0xF7F7F4 && hex(.page, .darkAqua) == 0x0E1013)
}
