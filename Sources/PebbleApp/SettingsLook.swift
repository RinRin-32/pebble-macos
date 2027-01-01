import AppKit
import SwiftUI

/// Everything in Settings is the system's own, a sidebar and grouped forms. Only
/// the accent is pebble's.
extension Color {
    static let moss = Color(
        nsColor: NSColor(name: nil) { look in
            look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 143 / 255, green: 176 / 255, blue: 107 / 255, alpha: 1)
                : NSColor(srgbRed: 79 / 255, green: 111 / 255, blue: 55 / 255, alpha: 1)
        })
    /// Behind white text, as in "Approve". In dark the accent is too light for it.
    static let mossFill = Color(
        nsColor: NSColor(name: nil) { look in
            look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 92 / 255, green: 126 / 255, blue: 65 / 255, alpha: 1)
                : NSColor(srgbRed: 79 / 255, green: 111 / 255, blue: 55 / 255, alpha: 1)
        })
    static let chatFill = Color(nsColor: NSColor(srgbRed: 191 / 255, green: 80 / 255, blue: 0, alpha: 1))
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
