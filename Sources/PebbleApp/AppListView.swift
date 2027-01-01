import PebbleProtocol
import SwiftUI

extension AppAccess {
    var title: String {
        switch self {
        case .never: "Never"
        case .allowed: "Allowed"
        case .onItsOwn: "Allowed, on Its Own"
        }
    }
}

/// One app of the list in Settings.
struct AppRow: View {
    let entry: AppEntry
    let computer: ComputerUse

    var body: some View {
        LabeledContent {
            Picker("Access for \(entry.app.name)", selection: access) {
                ForEach(AppAccess.allCases.reversed(), id: \.self) { access in
                    Text(access.title).tag(access).selectionDisabled(isPending && access > entry.access)
                }
            }
            .labelsHidden().fixedSize()
            Button("Remove", systemImage: "minus.circle") {
                Task { await computer.setAccess(nil, [entry.app]) }
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            .help("Remove, so the Mac asks again")
            .accessibilityLabel("Remove \(entry.app.name)")
            // For a blocked app this is more access.
            .disabled(isPending && entry.access == .never)
        } label: {
            HStack {
                AppLabel(app: entry.app)
                RowText(title: entry.app.name, note: note, warning: warning)
            }
        }
    }

    /// Until the touch only less access can be chosen.
    private var isPending: Bool { computer.pending.contains(entry.id.lowercased()) }

    var note: String? {
        let used = entry.lastUsed.map {
            "Last used \($0.formatted(.relative(presentation: .named).locale(Locale(identifier: "en"))))"
        }
        let refusal = computer.refusal(entry.app)
        let isUnsigned = refusal == nil && entry.access != .never && entry.signer == nil && warning == nil
        let lines = [refusal, isUnsigned ? "Not signed, so the Mac asks each time" : nil, used].compactMap { $0 }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private var warning: String? {
        guard entry.access != .never, computer.refusal(entry.app) == nil else { return nil }
        return computer.leftOut[entry.id.lowercased()]
    }

    private var access: Binding<AppAccess> {
        Binding(get: { entry.access }, set: { new in Task { await computer.setAccess(new, [entry.app]) } })
    }
}

private struct AppLabel: View {
    let app: AppInfo
    var body: some View {
        Image(nsImage: AppLookup.icon(app.bundleID)).resizable().frame(width: 24, height: 24)
            .accessibilityHidden(true)
    }
}

/// Picks from the installed apps, several at once.
struct AddAppsView: View {
    let preferences: Preferences
    let computer: ComputerUse
    @Environment(\.dismiss) private var dismiss
    @State var installed: [InstalledApp] = []
    @State private var chosen: Set<String> = []
    @State private var access = AppAccess.allowed
    @State private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Apps").font(.headline)
            TextField("Search", text: $search).textFieldStyle(.roundedBorder)
            List(shown) { item in
                Toggle(isOn: isChosen(item.id)) {
                    HStack {
                        AppLabel(app: item.app)
                        VStack(alignment: .leading) {
                            Text(item.app.name)
                            if let refusal = item.refusal {
                                Text(refusal).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .disabled(item.refusal != nil)
            }
            Picker("Access", selection: $access) {
                ForEach(AppAccess.allCases.reversed(), id: \.self) { Text($0.title).tag($0) }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(chosen.count > 1 ? "Add \(chosen.count) Apps" : "Add") {
                    let apps = installed.filter { chosen.contains($0.id) }.map(\.app)
                    Task {
                        if await computer.setAccess(access, apps) { dismiss() }
                    }
                }
                .disabled(chosen.isEmpty).keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent).tint(.mossFill)
            }
        }
        .padding(20)
        .frame(width: 420, height: 520)
        .task {
            guard installed.isEmpty else { return }
            let listed = Set(preferences.apps.map { $0.id.lowercased() })
            installed = InstalledApp.all(refusal: computer.refusal).filter { !listed.contains($0.id.lowercased()) }
        }
    }

    private var shown: [InstalledApp] {
        search.isEmpty ? installed : installed.filter { $0.app.name.localizedStandardContains(search) }
    }

    private func isChosen(_ id: String) -> Binding<Bool> {
        Binding(get: { chosen.contains(id) }, set: { if $0 { chosen.insert(id) } else { chosen.remove(id) } })
    }
}
