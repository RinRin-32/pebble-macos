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

    /// The one `steps` further, for the arrow keys. Stays at the ends.
    func moved(by steps: Int) -> Self {
        let all = Self.allCases
        return all[min(max(all.firstIndex(of: self)! + steps, 0), all.count - 1)]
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
    @State var section = SettingsSection.general

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Color.hair.frame(width: 1)
            page.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
        .frame(minWidth: 816, minHeight: 480)
        .task { await entries.refresh() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Settings").font(.title2.bold()).padding(.leading, 10).padding(.bottom, 10)
                .accessibilityAddTraits(.isHeader)
            ForEach(SettingsSection.allCases) { item in
                Button {
                    section = item
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.symbol).frame(width: 20)
                            .foregroundStyle(section == item ? Color.moss : .secondary)
                        Text(item.rawValue).lineLimit(1).fontWeight(section == item ? .semibold : .regular)
                        Spacer(minLength: 0)
                        if needsAttention(item) {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.warning)
                                .accessibilityLabel("Needs attention")
                        }
                    }
                    .padding(.horizontal, 10).frame(height: 34)
                    .background(section == item ? Color.chosen : .clear, in: .rect(cornerRadius: 8))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(section == item ? .isSelected : [])
            }
            Spacer()
        }
        // Room for the window's buttons.
        .padding(.top, 48).padding(.horizontal, 12)
        .frame(width: 266)
        .background(Color.card)
        .onMoveCommand { direction in
            if direction == .up { section = section.moved(by: -1) }
            if direction == .down { section = section.moved(by: 1) }
        }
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
                connection: connection, saveAddress: saveAddress)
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
    let connection: DeviceConnection
    let saveAddress: (PebbleAddress) -> Void

    var body: some View {
        SettingsPage(title: "General", note: "Which pebble this Mac belongs to.") {
            SettingsCard(title: "Address", note: "Your login is sent only to this address.") {
                AddressForm(text: $address, save: saveAddress).padding(16)
            }
            SettingsCard {
                SettingsRow("Connection", note: connection.state.text) {
                    if connection.state.waitsForPerson {
                        Button("Connect") { connection.reconnect() }
                    } else if connection.state == .connected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.moss)
                            .accessibilityHidden(true)
                    }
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
        SettingsPage(title: "Computer use", note: "Pebble works in the Mac apps you allow.") {
            if preferences.isStopped {
                SettingsNotice(text: "Stopped. No chat can use this Mac until you switch it on again.")
            }
            if preferences.listsAreDamaged {
                SettingsNotice(
                    text: "Part of the app list could not be read, so computer use was switched off. "
                        + "Check your apps before you switch it on.")
            }
            if computer.isOn, let warning = permissions.warning { SettingsNotice(text: "Not ready: \(warning).") }
            SettingsCard(note: StopKey.hint(isRegistered: hasStopKey)) {
                SwitchRow(
                    title: "Let pebble use apps on this Mac",
                    note: "It asks before it uses an app for the first time.",
                    isOn: Binding(get: { computer.isOn }, set: { computer.setOn($0) }))
                SwitchRow(
                    title: "Show what the agent sees", note: "A small window on top while pebble uses an app.",
                    isOn: Binding(get: { preferences.showsLive }, set: { preferences.showsLive = $0 }))
            }
            SettingsCard(title: "What macOS has to allow") {
                ForEach(SystemPermissions.Kind.allCases) { kind in
                    SettingsRow(kind.rawValue, note: kind.purpose, warning: permissions.help(kind)) {
                        if permissions.isGranted(kind) {
                            Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(Color.moss)
                        } else {
                            Button("Open System Settings…") { permissions.openSettings(kind) }
                                .accessibilityLabel("Open System Settings for \(kind.rawValue)")
                        }
                    }
                }
            }
        }
    }
}

private struct AppSettings: View {
    let preferences: Preferences
    let computer: ComputerUse
    @State private var isAdding = false

    var body: some View {
        SettingsPage(title: "Apps", note: "The Mac asks about every app that is not here.") {
            if computer.isOn, computer.needsConfirmation {
                SettingsCard {
                    SettingsRow(
                        "Not confirmed since the start", warning: "Until then the Mac asks about each app."
                    ) {
                        Button("Confirm…") { Task { await computer.confirmSaved() } }
                    }
                }
            }
            SettingsCard(
                note: "More access takes Touch ID. Sending, buying, deleting and the like take it in every app."
            ) {
                if preferences.apps.isEmpty { SettingsRow("None yet") { EmptyView() } }
                ForEach(preferences.apps) { AppRow(entry: $0, computer: computer) }
                SettingsRow("Add apps", note: "Several at once, with one touch.") {
                    Button("Add Apps…") { isAdding = true }
                }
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
