import AppKit
import SwiftUI

/// Calendar or reminders in Settings.
struct EntrySettings: View {
    let kind: EntryKind
    let entries: Entries

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { entries.access.isOn(kind) }, set: { set($0) })) {
                Text("Let pebble see your \(kind == .event ? "calendar" : "reminders")")
                Text("Only what you pick here. Works without computer use.")
            }
            if entries.access.isOn(kind) {
                if entries.granted.contains(kind) {
                    ForEach(entries.lists[kind] ?? []) { list in
                        Toggle(list.name, isOn: isPicked(list.id)).padding(.leading)
                    }
                } else {
                    LabeledContent("macOS does not allow it yet.") {
                        Button("Open System Settings…") { openSystemSettings() }
                    }
                    .foregroundStyle(.orange)
                }
            }
        } header: {
            Text(kind.name)
        }
    }

    private func set(_ on: Bool) { Task { await entries.setOn(on, kind) } }

    private func isPicked(_ id: String) -> Binding<Bool> {
        Binding(
            get: { entries.access.picked(kind).contains(id) }, set: { entries.setPicked($0, kind, id) })
    }

    private func openSystemSettings() {
        let page = kind == .event ? "Privacy_Calendars" : "Privacy_Reminders"
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)")!)
    }
}

struct EntryChangeSettings: View {
    @Bindable var entries: Entries

    var body: some View {
        Section {
            Toggle(isOn: $entries.access.changes) {
                Text("Let pebble make changes")
                Text(
                    "Pebble asks in the chat first. Off: it can only read. Events with other people never change. "
                        + "In a calendar you share, the others see changes.")
            }
        }
    }
}
