import PebbleKit
import SwiftUI

/// One chat.
struct ConversationView: View {
    let chats: Chats
    let live: LiveChat
    /// Where the chat can be seen, in the window.
    @State private var screen = CGRect.zero

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(ChatRow.rows(live.chat.entries, waiting: waiting)) { RowView(row: $0).equatable() }
                if let sending = live.chat.sending { MessageView(message: sending).opacity(0.6) }
                ForEach(live.chat.queued) { queued in
                    QueuedView(queued: queued) { Task { await chats.takeBack(queued) } }
                }
                if live.chat.activity == .thinking || live.chat.activity == .running {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(live.chat.isStopping ? "Stopping…" : "Working…").foregroundStyle(.secondary)
                    }
                }
                ForEach(live.cards) { CardView(live: live, card: $0, person: chats.userID, screen: screen) }
                if live.chat.activity == .error {
                    Button("Try again") { Task { await chats.retry() } }
                }
            }
            .frame(maxWidth: 700).padding(24)
            // A short chat begins at the top, a long one shows its end.
            .frame(maxWidth: .infinity, minHeight: screen.height, alignment: .top)
        }
        .defaultScrollAnchor(.bottom)
        // Without what lies under the toolbar and the message box.
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
        } action: {
            screen = $0
        }
        .overlay {
            if !live.chat.hasLoaded, live.connection == .connecting { ProgressView() }
        }
        .safeAreaInset(edge: .top, spacing: 0) { ModeBanner(live: live) }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                connection
                MessageBox(chats: chats, hint: "Reply", live: live)
            }
            .frame(maxWidth: 700).padding(.horizontal, 24).padding(.bottom, 16)
            .frame(maxWidth: .infinity).background(.background)
        }
        .toolbar { ModeButton(live: live, person: chats.userID, wasSet: chats.askingWasSet) }
        .task { await live.run() }
        .task {
            // Pebble does not tell when the mode changes.
            while !Task.isCancelled {
                await live.refreshMode()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .onChange(of: live.cards.map(\.id)) { old, new in
            guard !Set(new).isSubset(of: old) else { return }
            AccessibilityNotification.Announcement("Pebble asks for your approval.").post()
        }
    }

    private var waiting: Set<String> { Set(live.cards.flatMap(\.card.items).map(\.call)) }

    @ViewBuilder private var connection: some View {
        switch live.connection {
        case .lost: Label("No connection. Trying again…", systemImage: "wifi.slash").foregroundStyle(.secondary)
        case .ended(let problem): Warning(text: Words.problem(problem))
        case .connecting, .connected: EmptyView()
        }
    }
}

private struct RowView: View, Equatable {
    let row: ChatRow

    var body: some View {
        switch row.content {
        case .message(let message): MessageView(message: message)
        case .answer(let answer): AnswerView(answer: answer)
        case .steps(let steps): StepsView(steps: steps)
        case .note(let note, let text): NoteView(note: note, text: text)
        }
    }
}

private struct MessageView: View {
    let message: Chat.Message

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            ForEach(Array(message.files.enumerated()), id: \.offset) { _, file in
                Label(file.name.showingHidden, systemImage: file.kind == "image" ? "photo" : "doc").foregroundStyle(
                    .secondary)
            }
            if !message.text.isEmpty {
                Text(verbatim: message.text).textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
            }
        }
        .contextMenu { CopyButton(text: message.text) }
        .padding(.leading, 80).frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .combine).accessibilityLabel("You: \(message.text)")
    }
}

private struct QueuedView: View {
    let queued: Chat.Queued
    let takeBack: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            MessageView(message: .init(text: queued.text)).opacity(0.6)
            HStack {
                Text("Waits until pebble is ready")
                if queued.isMine {
                    Button("Take back", action: takeBack).buttonStyle(.borderless).foregroundStyle(.tint)
                }
            }
            .font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct AnswerView: View {
    /// Keeps what was read already. Not watched: the text that changes draws anew.
    private final class Reader {
        private var blocks = Blocks(isFinished: false)
        func read(_ answer: Chat.Answer) -> [Block] {
            blocks.update(answer.text, isFinished: !answer.isGrowing)
            return blocks.all
        }
    }
    let answer: Chat.Answer
    @State private var reader = Reader()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !answer.reasoning.isEmpty {
                DisclosureGroup("Thoughts") {
                    Text(verbatim: answer.reasoning).textSelection(.enabled).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .foregroundStyle(.secondary)
            }
            BlocksView(blocks: reader.read(answer))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu { CopyButton(text: answer.text) }
    }
}

private struct StepsView: View {
    let steps: [Chat.Step]
    @State private var isOpen = false

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(steps.enumerated()), id: \.offset) { _, step in StepView(step: step) }
            }
            .padding(.top, 6)
        } label: {
            HStack(spacing: 6) {
                state
                Text(verbatim: steps.count == 1 ? steps[0].shownTitle : "\(steps.count) steps")
                    .lineLimit(1).truncationMode(.middle)
            }
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var state: some View {
        if steps.contains(where: { $0.state == .running }) {
            ProgressView().controlSize(.mini).accessibilityLabel("Running")
        } else if steps.contains(where: { $0.state == .failed || $0.warning != nil }) {
            Image(systemName: "exclamationmark.circle").accessibilityLabel("Something failed")
        } else if steps.contains(where: { $0.state == .refused }) {
            Image(systemName: "hand.raised").accessibilityLabel("Denied")
        } else if steps.contains(where: { $0.state == .waiting }) {
            Image(systemName: "clock").accessibilityLabel("Waits")
        } else {
            Image(systemName: "checkmark.circle").accessibilityLabel("Done")
        }
    }
}

private struct StepView: View {
    let step: Chat.Step
    /// More than that is no fun to read here, and slow to draw.
    private static let longest = 20_000

    var body: some View {
        let output = step.shownOutput
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: step.shownTitle).font(.callout.monospaced()).textSelection(.enabled)
            if let warning = step.warning { Warning(text: warning).font(.callout) }
            if step.state == .refused { Text("Denied").font(.callout).foregroundStyle(.secondary) }
            if !output.isEmpty {
                ScrollView([.vertical, .horizontal]) {
                    Text(verbatim: String(output.suffix(Self.longest))).font(.callout.monospaced())
                        .textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 240).fixedSize(horizontal: false, vertical: true)
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct NoteView: View {
    let note: Chat.Note
    let text: String

    var body: some View {
        if note == .error {
            Warning(text: text)
        } else {
            Text(verbatim: note == .unknown ? "Not shown in this version: \(text)" : text)
                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct CopyButton: View {
    let text: String
    var body: some View {
        Button("Copy", systemImage: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
}
