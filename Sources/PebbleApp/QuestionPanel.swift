import AppKit
import PebbleProtocol
import SwiftUI

/// Shows one question at a time and waits for the answer. A cancelled task (Stop,
/// timeout, lost connection) closes it.
@MainActor
final class QuestionPanel {
    private(set) var panel: NSPanel?
    private var close: (() -> Void)?
    private var chooser: Any?
    /// A click meant for something else must not land on Allow.
    private let wait: Duration

    init(wait: Duration = .seconds(1)) { self.wait = wait }

    /// As if a button was pressed.
    func choose<Answer>(_ answer: Answer) { (chooser as? (Answer) -> Void)?(answer) }

    /// Whether a chat may use an app: once, always, or no.
    func ask(_ app: AppInfo, _ chat: ChatSession, canBeAlways: Bool) async -> AccessChoice {
        await ask(
            orElse: AccessChoice(.no), allows: { $0.answer != .no },
            content: { answer in
                AccessQuestion(
                    app: app, icon: AppLookup.icon(app.bundleID), chat: chat.shownTitle, wait: wait,
                    canBeAlways: canBeAlways, answer: answer)
            })
    }

    /// Whether to go on to Touch ID for the apps saved before.
    func confirm(_ saved: SavedApps) async -> Bool {
        await ask(orElse: false, allows: { $0 }, content: { SavedQuestion(saved: saved, wait: wait, answer: $0) })
    }

    /// Whether to go on to Touch ID for a sensitive action.
    func show(_ action: SensitiveAction, _ chat: ChatSession) async -> Bool {
        await ask(
            orElse: false, allows: { $0 },
            content: { answer in
                ActionQuestion(
                    action: action, icon: AppLookup.icon(action.app.bundleID), chat: chat.shownTitle, wait: wait,
                    answer: answer)
            })
    }

    private func ask<Answer: Sendable, Content: View>(
        orElse no: Answer, allows: @escaping (Answer) -> Bool, content: (@escaping (Answer) -> Void) -> Content
    ) async -> Answer {
        close?()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (reply: CheckedContinuation<Answer, Never>) in
                guard !Task.isCancelled else { return reply.resume(returning: no) }
                var open = true
                let answer: (Answer) -> Void = { [weak self] answer in
                    guard open else { return }
                    open = false
                    self?.panel?.orderOut(nil)
                    self?.panel = nil
                    self?.close = nil
                    self?.chooser = nil
                    reply.resume(returning: answer)
                }
                close = { answer(no) }
                let readyAt = ContinuousClock.now + wait
                let press: (Answer) -> Void = { choice in
                    if !allows(choice) || .now >= readyAt { answer(choice) }
                }
                chooser = press
                present(content(press))
            }
        } onCancel: {
            Task { @MainActor in self.close?() }
        }
    }

    private func present(_ content: some View) {
        // Does not take the keyboard: Return in another app must not answer.
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.level = .modalPanel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        let view = FirstClickHostingView(rootView: content)
        // The hidden title bar would leave an empty strip above the icon.
        view.safeAreaRegions = []
        panel.contentView = view
        panel.setContentSize(view.fittingSize)
        panel.center()
        panel.orderFrontRegardless()
        NSAccessibility.post(element: panel, notification: .created)
        self.panel = panel
    }
}

final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct AccessQuestion: View {
    let app: AppInfo
    let icon: NSImage
    let chat: String
    let wait: Duration
    let canBeAlways: Bool
    let answer: (AccessChoice) -> Void
    @State private var onItsOwn = false

    var body: some View {
        Question(icon: icon, title: "Allow pebble to use \(app.name)?", wait: wait) {
            Text("An agent wants to see and use the window of this app.")
                .font(.callout).foregroundStyle(.secondary)
            FromPebble("Chat title:", chat)
            Text(app.bundleID).font(.caption).foregroundStyle(.secondary)
            if !canBeAlways {
                Text("It is not signed, so it can only be allowed once.").font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Let this chat do routine things there on its own", isOn: $onItsOwn).font(.callout)
        } buttons: { ready in
            Button("Don’t Allow") { answer(.init(.no)) }
            if canBeAlways {
                Button("Always…") { answer(.init(.always, onItsOwn: onItsOwn)) }.disabled(!ready)
            }
            Button("Once…") { answer(.init(.once, onItsOwn: onItsOwn)) }.disabled(!ready)
        }
    }
}

private struct SavedQuestion: View {
    let saved: SavedApps
    let wait: Duration
    let answer: (Bool) -> Void

    var body: some View {
        Question(
            icon: NSApp.applicationIconImage, title: saved.title, wait: wait
        ) {
            Text(verbatim: saved.address).font(.callout)
            if !saved.items.isEmpty { list }
            Text(
                saved.items.isEmpty
                    ? "Computer use was on when pebble started. One touch confirms it."
                    : "From your list in Settings. One touch confirms it until pebble quits or is stopped."
            )
            .font(.callout).foregroundStyle(.secondary)
        } buttons: { ready in
            Button(saved.items.isEmpty ? "Not Now" : "Ask About Each") { answer(false) }
            Button("Confirm…") { answer(true) }.disabled(!ready)
        }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(saved.items) { item in
                    HStack {
                        Image(nsImage: AppLookup.icon(item.app.bundleID)).resizable().frame(width: 24, height: 24)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading) {
                            Text(verbatim: item.app.name)
                            if let note = item.note {
                                Warning(text: note).font(.caption).multilineTextAlignment(.leading)
                            }
                        }
                        Spacer()
                        Text(item.isOnItsOwn ? "On its own" : "Allowed").foregroundStyle(.secondary)
                    }
                }
            }
            .padding(8)
        }
        .frame(height: min(CGFloat(saved.items.count) * 44 + 8, 200))
        .background(.quaternary, in: .rect(cornerRadius: 6))
    }
}

private struct ActionQuestion: View {
    let action: SensitiveAction
    let icon: NSImage
    let chat: String
    let wait: Duration
    let answer: (Bool) -> Void

    var body: some View {
        Question(icon: icon, title: "Approve this in \(action.app.name)?", wait: wait) {
            Text(action.summary).font(.title3).lineLimit(4)
            if let text = action.text, !text.isEmpty {
                Text("Text from the agent:").font(.callout).foregroundStyle(.secondary)
                ScrollView {
                    Text(text).font(.callout.monospaced()).textSelection(.enabled).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(height: 90).background(.quaternary, in: .rect(cornerRadius: 6))
            }
            Text("Window: \(action.window)").font(.callout).foregroundStyle(.secondary).lineLimit(2)
            FromPebble("Chat title:", chat)
            if let reason = action.pebbleReason, !reason.isEmpty { FromPebble("Pebble says:", reason) }
        } buttons: { ready in
            Button("Don’t Approve") { answer(false) }
            Button("Approve…") { answer(true) }.disabled(!ready)
        }
    }
}

/// Words that are not ours: labelled, on their own line, never in a sentence.
private struct FromPebble: View {
    let label: String
    let text: String
    init(_ label: String, _ text: String) {
        self.label = label
        self.text = ChatSession.plainTitle(text)
    }

    var body: some View {
        HStack {
            Text(verbatim: label).foregroundStyle(.secondary)
            Text(verbatim: text).italic().lineLimit(1).truncationMode(.tail)
        }
        .font(.callout).padding(.horizontal, 10).padding(.vertical, 6)
        .background(.quaternary, in: .rect(cornerRadius: 6))
    }
}

private struct Question<Details: View, Buttons: View>: View {
    let icon: NSImage
    let title: String
    let wait: Duration
    @ViewBuilder let details: Details
    @ViewBuilder let buttons: (_ ready: Bool) -> Buttons
    @State private var ready = false

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: icon).resizable().frame(width: 56, height: 56).accessibilityHidden(true)
            Text(verbatim: title).font(.headline).multilineTextAlignment(.center)
            details.multilineTextAlignment(.center)
            HStack { buttons(ready) }.controlSize(.large)
        }
        .padding(20)
        .frame(width: 380)
        .tint(.moss)
        .task {
            try? await Task.sleep(for: wait)
            ready = true
        }
    }
}
