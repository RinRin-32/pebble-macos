import PebbleProtocol
import SwiftUI

struct SettingsView: View {
    let preferences: Preferences
    let computer: ComputerUse
    let connection: DeviceConnection
    let permissions: SystemPermissions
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
                        "Pebble asks before it uses an app for the first time. To stop it at any time, press \(StopKey.label)."
                    )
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
                }
                Text("After allowing Screen Recording, quit and open this app again.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !preferences.stoppedChats.isEmpty {
                Section("Stopped chats") {
                    ForEach(preferences.stoppedChats, id: \.id) { chat in
                        LabeledContent(chat.shownTitle) {
                            Button("Allow Again") { computer.allowAgain(chat) }
                        }
                    }
                }
            }
            Section {
                if preferences.apps.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                ForEach(preferences.apps) { AppRow(entry: $0, computer: computer) }
                Button("Add Apps…") { isAdding = true }
            } header: {
                Text("Apps")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("The Mac asks about every app that is not here. More access takes Touch ID.")
                    Text("Sending, buying, deleting and the like take Touch ID in every app.")
                    if preferences.ownIsPaused, preferences.apps.contains(where: { $0.access == .onItsOwn }) {
                        Text("“On its own” is paused by Stop. Switch computer use off and on to go on.")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 640)
        .sheet(isPresented: $isAdding) { AddAppsView(preferences: preferences, computer: computer) }
    }
}

extension ChatSession {
    var shownTitle: String {
        // From pebble: one short line, whatever it holds.
        let line = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.isEmpty ? "Untitled chat" : String(line.prefix(60))
    }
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
