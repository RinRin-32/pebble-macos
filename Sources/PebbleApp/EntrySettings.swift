import AppKit
import SwiftUI

/// Calendar and reminders in Settings.
struct EntrySettings: View {
    @Bindable var entries: Entries

    var body: some View {
        SettingsPage(
            title: "Calendar and reminders", note: "Pebble sees only what you pick. Works without computer use."
        ) {
            ForEach(EntryKind.allCases, id: \.self) { card($0) }
            if entries.access.hasEntries {
                SettingsCard(
                    title: "Changes",
                    note: "Events with other people in them are never changed or deleted. "
                        + "In a calendar you share, the others see changes."
                ) {
                    SwitchRow(
                        title: "Let pebble make changes", note: "It asks in the chat first. Off: it can only read.",
                        isOn: $entries.access.changes)
                }
            }
        }
    }

    private func card(_ kind: EntryKind) -> some View {
        SettingsCard(title: kind.name) {
            SwitchRow(
                title: kind == .event ? "Let pebble see your calendar" : "Let pebble see your reminders",
                note: kind == .event ? "Then pick the calendars." : "Then pick the lists.",
                isOn: Binding(
                    get: { entries.access.isOn(kind) }, set: { on in Task { await entries.setOn(on, kind) } }))
            if entries.access.isOn(kind) {
                if entries.granted.contains(kind) {
                    ForEach(entries.lists[kind] ?? []) { list in
                        SwitchRow(
                            title: list.name, note: list.writable ? nil : "Can only be read",
                            isOn: Binding(
                                get: { entries.access.picked(kind).contains(list.id) },
                                set: { entries.setPicked($0, kind, list.id) }))
                    }
                } else {
                    SettingsRow(kind.name, warning: "macOS does not allow it yet.") {
                        Button("Open System Settings…") { openSystemSettings(kind) }
                            .accessibilityLabel("Open System Settings for \(kind.name)")
                    }
                }
            }
        }
    }

    private func openSystemSettings(_ kind: EntryKind) {
        let page = kind == .event ? "Privacy_Calendars" : "Privacy_Reminders"
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)")!)
    }
}
