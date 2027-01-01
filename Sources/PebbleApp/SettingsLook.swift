import AppKit
import SwiftUI

/// The windows are the system's own. Only the accent is pebble's, and the page's
/// colours around the page.
extension NSColor {
    static func adaptive(light: Int, dark: Int) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .hex(dark) : .hex(light) }
    }
    static func hex(_ value: Int) -> NSColor {
        func part(_ shift: Int) -> CGFloat { CGFloat(value >> shift & 255) / 255 }
        return NSColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: 1)
    }
    /// Pebble's page, as in its base.css, and the bars at its top and side.
    static let page = adaptive(light: PageLook.light.page, dark: PageLook.dark.page)
    static let pageBar = adaptive(light: PageLook.light.bar, dark: PageLook.dark.bar)
}

extension Color {
    static let moss = Color(nsColor: .adaptive(light: 0x4F6F37, dark: 0x8FB06B))
    /// Behind white text, as in "Approve". In dark the accent is too light for it.
    /// The system writes white on it too, so scripts/Assets.xcassets has the same.
    static let mossFill = Color(nsColor: .adaptive(light: 0x4F6F37, dark: 0x5C7E41))
    static let chatFill = Color(nsColor: .hex(0xBF5000))
    static let page = Color(nsColor: .page)
    static let pageBar = Color(nsColor: .pageBar)
}

/// What the system draws itself, such as the ring around a field and selected text,
/// takes the accent of the Mac. "Multicolour" means: the accent of the app, which
/// the bundle names. Apple does not document the number; if it changes, the
/// person's accent is back. Only for this process, nothing is saved. Call it
/// before the application is made.
func useOwnAccent(_ defaults: UserDefaults = .standard) {
    var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    arguments["AppleAccentColor"] = -2
    arguments["AppleHighlightColor"] = ""
    defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
}

/// How the window around a page looks. The page can be dark while the Mac is light.
struct PageLook: Equatable {
    static let light = (page: 0xF7F7F4, bar: 0xFFFFFF)
    static let dark = (page: 0x0E1013, bar: 0x15181C)
    let isDark: Bool
    /// Of the title bar. On a page that is not pebble's, the colour of that page.
    let bar: Int

    init?(page: NSColor) {
        guard let color = page.usingColorSpace(.sRGB), color.alphaComponent == 1 else { return nil }
        let parts = [color.redComponent, color.greenComponent, color.blueComponent]
        let value = parts.reduce(0) { $0 << 8 | Int(($1 * 255).rounded()) }
        isDark = 0.299 * parts[0] + 0.587 * parts[1] + 0.114 * parts[2] < 0.5
        bar = value == Self.light.page ? Self.light.bar : value == Self.dark.page ? Self.dark.bar : value
    }
}

/// Something the person should look at. The colour is only on the symbol: orange
/// text is hard to read on white.
struct Warning: View {
    let text: String

    var body: some View {
        Label {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}

/// A title with a short line below it, as the system writes it in a form.
struct RowText: View {
    let title: String
    var note: String?
    var warning: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title).lineLimit(2).help(Text(verbatim: title))
            if let note { Text(verbatim: note).font(.subheadline).foregroundStyle(.secondary) }
            if let warning { Warning(text: warning).font(.subheadline) }
        }
    }
}
