import AppKit
import SwiftUI

/// The parts Settings is made of: a page with cards, and rows with a title, one
/// short line and a control on the right. The colours are those of pebble's page.
extension Color {
    static let moss = adaptive(light: 0x4F6F37, dark: 0x8FB06B)
    static let page = adaptive(light: 0xF7F8F3, dark: 0x0E1013)
    static let card = adaptive(light: 0xFFFFFF, dark: 0x15181C)
    static let hair = adaptive(light: 0xDFE2D9, dark: 0x2A2E35)
    static let chosen = adaptive(light: 0xEBEEE6, dark: 0x282E28)
    /// Readable on a card, unlike the system's orange on white.
    static let warning = adaptive(light: 0x9A5B00, dark: 0xF0B050)

    private static func adaptive(light: Int, dark: Int) -> Color {
        Color(
            nsColor: NSColor(name: nil) { look in
                let hex = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                return NSColor(
                    srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
                    blue: Double(hex & 255) / 255, alpha: 1)
            })
    }
}

struct SettingsPage<Content: View>: View {
    let title: String
    let note: String
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                    Text(note).foregroundStyle(.secondary)
                }
                content
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 36).padding(.top, 44).padding(.bottom, 36)
            .frame(maxWidth: .infinity)
        }
        .background(Color.page)
    }
}

/// Rows with a line between them.
struct SettingsCard<Content: View>: View {
    var title: String?
    var note: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(.headline).accessibilityAddTraits(.isHeader) }
            VStack(spacing: 0) { content }
                // Every row draws the line above itself; the first one's is cut off.
                .padding(.top, -1).clipShape(.rect(cornerRadius: 12))
                .background(Color.card, in: .rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.hair) }
            if let note { Text(note).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 4) }
        }
    }
}

struct SettingsRow<Icon: View, Control: View>: View {
    let title: String
    var note: String?
    /// Something the person should look at.
    var warning: String?
    @ViewBuilder let icon: Icon
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 12) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).fontWeight(.medium).lineLimit(2).help(Text(verbatim: title))
                if let note { Text(verbatim: note).font(.callout).foregroundStyle(.secondary) }
                if let warning { Text(verbatim: warning).font(.callout).foregroundStyle(Color.warning) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            control
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .overlay(alignment: .top) { Color.hair.frame(height: 1) }
    }
}

extension SettingsRow where Icon == EmptyView {
    init(_ title: String, note: String? = nil, warning: String? = nil, @ViewBuilder control: () -> Control) {
        self.init(title: title, note: note, warning: warning, icon: { EmptyView() }, control: control)
    }
}

/// A row with a switch. The whole text belongs to the switch for VoiceOver.
struct SwitchRow: View {
    let title: String
    var note: String?
    let isOn: Binding<Bool>

    var body: some View {
        SettingsRow(title, note: note) {
            Toggle(isOn: isOn) {
                Text(verbatim: title)
                if let note { Text(verbatim: note) }
            }
            .labelsHidden().toggleStyle(.switch).tint(.moss)
        }
    }
}

/// Something to look at, above the cards.
struct SettingsNotice: View {
    let text: String

    var body: some View {
        Label {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .foregroundStyle(Color.warning)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.warning.opacity(0.12), in: .rect(cornerRadius: 12))
    }
}
