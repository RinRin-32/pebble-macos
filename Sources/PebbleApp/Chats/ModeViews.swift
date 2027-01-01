import PebbleKit
import SwiftUI

/// How this chat approves. Buttons and not a menu, so that it can be seen who
/// pressed them.
struct ModeButton: View {
    let live: LiveChat
    let person: String?
    var wasSet: () -> Void = {}
    @State private var isOpen = false
    @State private var asksForFull = false
    @State private var problem: String?

    var body: some View {
        Button {
            isOpen = true
        } label: {
            Label(live.mode?.kind.title ?? "…", systemImage: live.mode?.kind.symbol ?? "hand.raised")
                .labelStyle(.titleAndIcon)
        }
        .disabled(live.mode == nil)
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach([ApprovalMode.Kind.ask, .auto, .fullAccess], id: \.self) { kind in
                    HStack {
                        RowText(title: kind.title, note: kind.note)
                        Spacer()
                        if live.mode?.kind == kind {
                            Image(systemName: "checkmark").accessibilityLabel("In use")
                        } else if kind == .ask || live.mode?.allowed.contains(kind) == true {
                            PersonButton(kind == .fullAccess ? "Use…" : "Use") {
                                if kind == .fullAccess { asksForFull = true } else { set(kind, $0) }
                            }
                        }
                    }
                }
                if live.mode?.kind == .auto, live.mode?.hasJudge == false {
                    Warning(text: "Pebble has no judge, so it asks every time.").font(.callout)
                }
                if asksForFull {
                    Divider()
                    Warning(text: "Everything runs without asking, also what waits now. Really?")
                    HStack {
                        Spacer()
                        Button("Cancel") { asksForFull = false }
                        PersonButton("Give full access", role: .destructive) {
                            set(.fullAccess, $0, hasConfirmed: true)
                        }
                    }
                }
                if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            }
            .padding(16).frame(width: 340)
            .onDisappear { (asksForFull, problem) = (false, nil) }
        }
    }

    private func set(_ kind: ApprovalMode.Kind, _ press: Press, hasConfirmed: Bool = false) {
        Task {
            do {
                try await live.setMode(kind, press: press, hasConfirmed: hasConfirmed, as: person)
                wasSet()
                isOpen = false
            } catch { problem = Words.problem(error) }
        }
    }
}

/// What the next chat begins with.
struct StartMenus: View {
    @Bindable var chats: Chats
    @State private var showsAsking = false
    @State private var problem: String?

    var body: some View {
        HStack(spacing: 24) {
            if !chats.choices.models.isEmpty {
                Menu("Model: \((chats.model ?? chats.usualModel ?? "Standard").showingHidden)") {
                    Picker("Model", selection: $chats.model) {
                        Text("Standard" + (chats.usualModel.map { " (\($0.showingHidden))" } ?? "")).tag(String?.none)
                        ForEach(chats.choices.models) { model in
                            let more = model.model.isEmpty || model.model == model.id ? "" : " (\(model.model))"
                            Text((model.id + more).showingHidden).tag(Optional(model.id))
                        }
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
            }
            if !chats.choices.projects.isEmpty {
                let name = chats.choices.projects.first { $0.id == chats.project }?.name
                Menu("Project: \((name ?? "None").showingHidden)") {
                    Picker("Project", selection: $chats.project) {
                        Text("None").tag(String?.none)
                        ForEach(chats.choices.projects) { Text($0.name.showingHidden).tag(Optional($0.id)) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
            }
            asking
        }
        .menuStyle(.button).buttonStyle(.borderless).lineLimit(1).tint(.moss)
        .task(id: chats.userID) { await chats.loadChoices() }
    }

    /// A button and not a menu, so that it can be seen who pressed.
    private var asking: some View {
        Button {
            (problem, showsAsking) = (nil, true)
        } label: {
            HStack(spacing: 4) {
                Text(chats.nextAsking.map { $0 == .ask ? "Asks before acting" : $0.title } ?? "Asks as set on pebble")
                Image(systemName: "chevron.down").imageScale(.small).accessibilityHidden(true)
            }
        }
        .popover(isPresented: $showsAsking, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach([ApprovalMode.Kind.ask, .auto], id: \.self) { kind in
                    HStack {
                        RowText(title: kind.title, note: kind.note)
                        Spacer()
                        if chats.nextAsking == kind {
                            Image(systemName: "checkmark").accessibilityLabel("In use")
                        } else {
                            PersonButton("Use") { choose(kind, $0) }
                        }
                    }
                }
                if chats.choices.usualMode != nil, !chats.choices.hasJudge {
                    Warning(text: "Pebble has no judge, so Auto asks every time.").font(.callout)
                }
                Text("For this new chat. Full access can be given in the chat itself.")
                    .font(.callout).foregroundStyle(.secondary)
                if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            }
            .padding(16).frame(width: 340).buttonStyle(.automatic)
        }
    }

    private func choose(_ kind: ApprovalMode.Kind, _ press: Press) {
        do {
            try chats.choose(kind, press: press)
            showsAsking = false
        } catch { problem = Words.problem(error) }
    }
}

/// Stays as long as things can run without a question.
struct ModeBanner: View {
    let live: LiveChat
    var body: some View {
        if let mode = live.mode, mode.needsBanner {
            Warning(
                text: mode.kind == .unknown
                    ? "It is not known whether this chat asks before it acts."
                    : "This chat acts without asking you."
            )
            .padding(8).frame(maxWidth: .infinity).background(.bar)
        }
    }
}

extension ApprovalMode.Kind {
    var title: String {
        switch self {
        case .ask: "Asks"
        case .auto: "Auto"
        case .fullAccess: "Full access"
        case .neverAsks: "Never asks"
        case .unknown: "Unknown"
        }
    }
    var note: String {
        switch self {
        case .ask: "You approve what pebble wants to do."
        case .auto: "Pebble's judge approves what is harmless, and asks about the rest."
        case .fullAccess: "Everything runs without asking."
        case .neverAsks, .unknown: ""
        }
    }
    var symbol: String { self == .ask ? "hand.raised" : self == .auto ? "checkmark.shield" : "exclamationmark.shield" }
}
