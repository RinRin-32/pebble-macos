import AppKit
import SwiftUI

/// Calendar and reminders in Settings.
struct EntrySettings: View {
    @Bindable var entries: Entries

    var body: some View {
        Form {
            ForEach(EntryKind.allCases, id: \.self) { section($0) }
            Section {
            } footer: {
                Text("Works without computer use.")
            }
            if entries.access.hasEntries {
                Section {
                    Toggle(isOn: $entries.access.changes) {
                        Text("Let pebble make changes")
                        Text("It asks in the chat first. Off: it can only read.")
                    }
                } header: {
                    Text("Changes")
                } footer: {
                    Text(
                        "Events with other people in them are never changed or deleted. "
                            + "In a calendar you share, the others see changes.")
                }
            }
        }
    }

    private func section(_ kind: EntryKind) -> some View {
        Section(kind.name) {
            Toggle(
                isOn: Binding(
                    get: { entries.access.isOn(kind) }, set: { on in Task { await entries.setOn(on, kind) } })
            ) {
                Text(kind == .event ? "Let pebble see your calendar" : "Let pebble see your reminders")
                Text(kind == .event ? "It sees only the calendars you pick." : "It sees only the lists you pick.")
            }
            if entries.access.isOn(kind) {
                if entries.granted.contains(kind) {
                    ForEach(entries.lists[kind] ?? []) { list in
                        Toggle(
                            isOn: Binding(
                                get: { entries.access.picked(kind).contains(list.id) },
                                set: { entries.setPicked($0, kind, list.id) })
                        ) {
                            RowText(title: list.name, note: list.writable ? nil : "Can only be read")
                        }
                        .toggleStyle(.checkbox)
                    }
                } else {
                    LabeledContent {
                        Button("Open System Settings…") { openSystemSettings(kind) }
                            .accessibilityLabel("Open System Settings for \(kind.name)")
                    } label: {
                        Warning(text: "macOS does not allow it yet.")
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
