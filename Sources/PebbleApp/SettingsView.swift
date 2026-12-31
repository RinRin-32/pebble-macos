import PebbleProtocol
import SwiftUI

struct SettingsView: View {
    let preferences: Preferences
    let computer: ComputerUse
    let connection: DeviceConnection
    let permissions: SystemPermissions
    let hasStopKey: Bool
    let saveAddress: (PebbleAddress) -> Void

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
                if preferences.isStopped {
                    Text("Stopped. No chat can use this Mac until you switch it on again.").foregroundStyle(.orange)
                }
                if preferences.listsAreDamaged {
                    Text(
                        "Part of the app lists could not be read, so computer use was switched off. Check the blocked apps below before you switch it on."
                    )
                    .foregroundStyle(.orange)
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
            Section("Always allowed apps") {
                AppRows(apps: preferences.allowedApps, empty: "None. Apps you answer with Always appear here.") {
                    computer.removeAllowed($0)
                }
            }
            Section {
                AppRows(apps: preferences.blockedApps, empty: "None") { computer.unblock($0) }
                Button("Add App…") { if let app = AppLookup.choose() { computer.block(app) } }
            } header: {
                Text("Blocked apps")
            } footer: {
                Text("Add banking apps here. Password managers, terminals and System Settings are always blocked.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 640)
    }
}

private struct AppRows: View {
    let apps: [AppInfo]
    let empty: String
    let remove: (AppInfo) -> Void

    var body: some View {
        if apps.isEmpty { Text(empty).foregroundStyle(.secondary) }
        ForEach(apps, id: \.bundleID) { app in
            HStack {
                Image(nsImage: AppLookup.icon(app.bundleID)).resizable().frame(width: 20, height: 20)
                    .accessibilityHidden(true)
                Text(app.name)
                Spacer()
                Button("Remove") { remove(app) }.accessibilityLabel("Remove \(app.name)")
            }
        }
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
