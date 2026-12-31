import PebbleProtocol
import SwiftUI

struct SettingsView: View {
    let preferences: Preferences
    let computer: ComputerUse
    let entries: Entries
    let connection: DeviceConnection
    let permissions: SystemPermissions
    let hasStopKey: Bool
    let saveAddress: (PebbleAddress) -> Void
    @State private var isAdding = false

    var body: some View {
        Form {
            Section("Pebble") {
                AddressForm(text: preferences.address?.url.absoluteString ?? "", save: saveAddress)
                LabeledContent("Connection") {
                    Text(connection.state.text)
                    if connection.state.waitsForPerson {
                        Button("Connect") { connection.reconnect() }
                    }
                }
            }
            Section("Computer use") {
                Toggle(isOn: Binding(get: { computer.isOn }, set: { computer.setOn($0) })) {
                    Text("Let pebble use apps on this Mac")
                    Text(
                        "Pebble asks before it uses an app for the first time. \(StopKey.hint(isRegistered: hasStopKey))"
                    )
                }
                Toggle(isOn: Binding(get: { preferences.showsLive }, set: { preferences.showsLive = $0 })) {
                    Text("Show what the agent sees")
                    Text("A small window on top while pebble uses an app.")
                }
                if preferences.isStopped {
                    Text("Stopped. No chat can use this Mac until you switch it on again.").foregroundStyle(.orange)
                }
                if preferences.listsAreDamaged {
                    Text(
                        "Part of the app list could not be read, so computer use was switched off. Check the apps below before you switch it on."
                    )
                    .foregroundStyle(.orange)
                }
                if computer.isOn, let warning = permissions.warning {
                    Text("Not ready: \(warning).").foregroundStyle(.orange)
                }
                ForEach(SystemPermissions.Kind.allCases) { kind in
                    LabeledContent {
                        if permissions.isGranted(kind) {
                            Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Button("Open System Settings…") { permissions.openSettings(kind) }
                        }
                    } label: {
                        Text(kind.rawValue)
                        Text(kind.purpose)
                    }
                    if let help = permissions.help(kind) {
                        Text(help).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                if preferences.apps.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                ForEach(preferences.apps) { AppRow(entry: $0, computer: computer) }
                if computer.isOn, computer.needsConfirmation {
                    LabeledContent("Not confirmed since the start, so the Mac asks about each app.") {
                        Button("Confirm…") { Task { await computer.confirmSaved() } }
                    }
                    .foregroundStyle(.orange)
                }
                Button("Add Apps…") { isAdding = true }
            } header: {
                Text("Apps")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("The Mac asks about every app that is not here. More access takes Touch ID.")
                    Text("Sending, buying, deleting and the like take Touch ID in every app.")
                }
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            EntrySettings(kind: .event, entries: entries)
            EntrySettings(kind: .reminder, entries: entries)
            if entries.access.hasEntries { EntryChangeSettings(entries: entries) }
        }
        .formStyle(.grouped)
        .task { await entries.refresh() }
        .frame(width: 520, height: 640)
        .sheet(isPresented: $isAdding) { AddAppsView(preferences: preferences, computer: computer) }
    }
}

extension ChatSession {
    var shownTitle: String { title.isEmpty ? "Untitled chat" : title }
}

extension DeviceConnection.State {
    var waitsForPerson: Bool { if case .closed = self { true } else { false } }

    var text: String {
        switch self {
        case .signedOut: "Not logged in"
        case .connecting: "Connecting…"
        case .connected: "Connected"
        case .waiting(let reason): reason
        case .closed(let reason): reason
        }
    }
}
