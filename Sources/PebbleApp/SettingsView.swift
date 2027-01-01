import PebbleKit
import PebbleProtocol
import SwiftUI

/// The sections on the left.
enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "General"
    case computer = "Computer use"
    case apps = "Apps"
    case entries = "Calendar and reminders"
    var id: Self { self }

    var symbol: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .computer: "cursorarrow.rays"
        case .apps: "square.grid.2x2"
        case .entries: "calendar"
        }
    }
}

/// What is typed but not saved. Stays when another section is shown, but not
/// when the window closes: it would look like the address in use.
@MainActor @Observable
final class TypedAddress {
    var text: String?

    func forget(whenCloses window: NSWindow) {
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.text = nil }
        }
    }
}

struct SettingsView: View {
    let preferences: Preferences
    let computer: ComputerUse
    let entries: Entries
    let connection: DeviceConnection
    let permissions: SystemPermissions
    let hasStopKey: Bool
    let typedAddress: TypedAddress
    let saveAddress: (PebbleAddress) -> Void
    /// The window is called like the section.
    let showTitle: (String) -> Void
    @State var section = SettingsSection.general

    var body: some View {
        // Always both columns: there is no button to bring the sidebar back.
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(SettingsSection.allCases, selection: shown) { item in
                Label(item.rawValue, systemImage: item.symbol)
                    .badge(needsAttention(item) ? attentionMark(item) : nil)
                    .accessibilityValue(needsAttention(item) ? "Needs attention" : "")
                    .listItemTint(.monochrome)
            }
            // Before the width, or the width does not count.
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(250)
        } detail: {
            page.formStyle(.grouped)
        }
        .tint(.moss)
        .frame(minWidth: 740, minHeight: 480)
        .task { await entries.refresh() }
        .onChange(of: section) { showTitle(section.rawValue) }
    }

    /// Orange cannot be seen well on the chosen row, whose page says it anyway.
    private func attentionMark(_ item: SettingsSection) -> Text {
        let mark = Text(Image(systemName: "exclamationmark.circle.fill"))
        return item == section ? mark : mark.foregroundStyle(.orange)
    }

    /// A click beside the entries does not leave the window empty.
    private var shown: Binding<SettingsSection?> {
        Binding(get: { section }, set: { if let new = $0 { section = new } })
    }

    private func needsAttention(_ section: SettingsSection) -> Bool {
        switch section {
        case .general: connection.state.waitsForPerson
        case .computer:
            preferences.isStopped || preferences.listsAreDamaged || computer.isOn && permissions.warning != nil
        case .apps: computer.isOn && computer.needsConfirmation
        case .entries: EntryKind.allCases.contains { entries.access.isOn($0) && !entries.granted.contains($0) }
        }
    }

    @ViewBuilder private var page: some View {
        switch section {
        case .general:
            GeneralSettings(
                address: Binding(
                    get: { typedAddress.text ?? preferences.address?.url.absoluteString ?? "" },
                    set: { typedAddress.text = $0 }),
                preferences: preferences, connection: connection, saveAddress: saveAddress)
        case .computer:
            ComputerSettings(
                preferences: preferences, computer: computer, permissions: permissions, hasStopKey: hasStopKey)
        case .apps: AppSettings(preferences: preferences, computer: computer)
        case .entries: EntrySettings(entries: entries)
        }
    }
}

private struct GeneralSettings: View {
    @Binding var address: String
    let preferences: Preferences
    let connection: DeviceConnection
    let saveAddress: (PebbleAddress) -> Void

    var body: some View {
        Form {
            Section {
                AddressForm(text: $address, save: saveAddress)
            } header: {
                Text("Address")
            } footer: {
                Text("Your login is sent only to this address.")
            }
            Section {
                LabeledContent {
                    if connection.state.waitsForPerson {
                        Button("Connect") { connection.reconnect() }
                    } else if connection.state == .connected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint).accessibilityHidden(true)
                    }
                } label: {
                    RowText(title: "Connection", note: connection.state.text)
                }
            }
            Section {
                Toggle(isOn: Binding(get: { preferences.nativeChats }, set: { preferences.nativeChats = $0 })) {
                    Text("Native chats")
                    Text("New and not finished. You log in once more. Off shows pebble's web page.")
                }
            }
        }
    }
}

private struct ComputerSettings: View {
    let preferences: Preferences
    let computer: ComputerUse
    let permissions: SystemPermissions
    let hasStopKey: Bool

    var body: some View {
        Form {
            if !warnings.isEmpty {
                Section { ForEach(warnings, id: \.self) { Warning(text: $0) } }
            }
            Section {
                Toggle(isOn: Binding(get: { computer.isOn }, set: { computer.setOn($0) })) {
                    Text("Let pebble use apps on this Mac")
                    Text("It asks before it uses an app for the first time.")
                }
                Toggle(isOn: Binding(get: { preferences.showsLive }, set: { preferences.showsLive = $0 })) {
                    Text("Show what the agent sees")
                    Text("A small window on top while pebble uses an app.")
                }
            } footer: {
                Text(StopKey.hint(isRegistered: hasStopKey))
            }
            Section("What macOS has to allow") {
                ForEach(SystemPermissions.Kind.allCases) { kind in
                    LabeledContent {
                        if permissions.isGranted(kind) {
                            Text("Allowed")
                        } else {
                            Button("Open System Settings…") { permissions.openSettings(kind) }
                                .accessibilityLabel("Open System Settings for \(kind.rawValue)")
                        }
                    } label: {
                        RowText(title: kind.rawValue, note: kind.purpose, warning: permissions.help(kind))
                    }
                }
            }
        }
    }

    private var warnings: [String] {
        var all: [String] = []
        if preferences.isStopped { all.append("Stopped. No chat can use this Mac until you switch it on again.") }
        if preferences.listsAreDamaged {
            all.append(
                "Part of the app list could not be read, so computer use was switched off. "
                    + "Check your apps before you switch it on.")
        }
        if computer.isOn, let warning = permissions.warning { all.append("Not ready: \(warning).") }
        return all
    }
}

private struct AppSettings: View {
    let preferences: Preferences
    let computer: ComputerUse
    @State private var isAdding = false

    var body: some View {
        Form {
            if computer.isOn, computer.needsConfirmation {
                LabeledContent {
                    Button("Confirm…") { Task { await computer.confirmSaved() } }
                } label: {
                    RowText(title: "Not confirmed since the start", warning: "Until then the Mac asks about each app.")
                }
            }
            Section {
                if preferences.apps.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                ForEach(preferences.apps) { AppRow(entry: $0, computer: computer) }
                LabeledContent {
                    Button("Add Apps…") { isAdding = true }
                } label: {
                    RowText(title: "Add apps", note: "Several at once, with one touch.")
                }
            } header: {
                Text("The Mac asks about every app that is not here.")
            } footer: {
                Text("More access takes Touch ID. Sending, buying, deleting and the like take it in every app.")
            }
        }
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
