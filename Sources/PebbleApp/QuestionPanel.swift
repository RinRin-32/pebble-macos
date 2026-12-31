import AppKit
import PebbleProtocol
import SwiftUI

/// Shows one question at a time and waits for the answer. A cancelled task (Stop,
/// timeout, lost connection) closes it.
@MainActor
final class QuestionPanel {
    private(set) var panel: NSPanel?
    private var close: (() -> Void)?

    /// Whether a chat may use an app: once, always, or no.
    func ask(_ app: AppInfo, _ chat: ChatSession) async -> AccessChoice {
        await ask(orElse: AccessChoice(.no)) { answer in
            AccessQuestion(app: app, icon: AppLookup.icon(app.bundleID), chat: chat.shownTitle, answer: answer)
        }
    }

    /// Whether to go on to Touch ID for a sensitive action.
    func show(_ action: SensitiveAction, _ chat: ChatSession) async -> Bool {
        await ask(orElse: false) { answer in
            ActionQuestion(
                action: action, icon: AppLookup.icon(action.app.bundleID), chat: chat.shownTitle, answer: answer)
        }
    }

    private func ask<Answer: Sendable, Content: View>(
        orElse no: Answer, _ content: (@escaping (Answer) -> Void) -> Content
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
                    reply.resume(returning: answer)
                }
                close = { answer(no) }
                present(content(answer))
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
        panel.contentView = view
        panel.setContentSize(view.fittingSize)
        panel.center()
        panel.orderFrontRegardless()
        NSAccessibility.post(element: panel, notification: .created)
        self.panel = panel
    }
}

private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct AccessQuestion: View {
    let app: AppInfo
    let icon: NSImage
    let chat: String
    let answer: (AccessChoice) -> Void
    @State private var onItsOwn = false

    var body: some View {
        Question(icon: icon, title: "Allow pebble to use \(app.name)?") {
            Text("The chat “\(chat)” wants to see and use its window.")
                .font(.callout).foregroundStyle(.secondary)
            Text(app.bundleID).font(.caption).foregroundStyle(.tertiary)
            Toggle("Let this chat do routine things there on its own", isOn: $onItsOwn).font(.callout)
        } buttons: { ready in
            Button("Don’t Allow") { answer(.init(.no)) }
            Button("Always…") { answer(.init(.always, onItsOwn: onItsOwn)) }.disabled(!ready)
            Button("Once…") { answer(.init(.once, onItsOwn: onItsOwn)) }.disabled(!ready)
        }
    }
}

private struct ActionQuestion: View {
    let action: SensitiveAction
    let icon: NSImage
    let chat: String
    let answer: (Bool) -> Void

    var body: some View {
        Question(icon: icon, title: "Approve this in \(action.app.name)?") {
            Text(action.summary).font(.title3).lineLimit(4)
            if let text = action.text, !text.isEmpty {
                ScrollView {
                    Text(text).font(.callout.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(height: 90).background(.quaternary, in: .rect(cornerRadius: 6))
            }
            Text("Window “\(action.window)”, for the chat “\(chat)”")
                .font(.callout).foregroundStyle(.secondary).lineLimit(3)
            if let reason = action.pebbleReason, !reason.isEmpty {
                Text("Pebble says: “\(reason)”").font(.callout).foregroundStyle(.secondary).lineLimit(4)
            }
        } buttons: { ready in
            Button("Don’t Approve") { answer(false) }
            Button("Approve…") { answer(true) }.disabled(!ready)
        }
    }
}

private struct Question<Details: View, Buttons: View>: View {
    let icon: NSImage
    let title: String
    @ViewBuilder let details: Details
    @ViewBuilder let buttons: (_ ready: Bool) -> Buttons
    /// A click meant for something else must not land on Allow.
    @State private var ready = false

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: icon).resizable().frame(width: 56, height: 56).accessibilityHidden(true)
            Text(verbatim: title).font(.headline)
            details.multilineTextAlignment(.center)
            HStack { buttons(ready) }.controlSize(.large)
        }
        .padding(20)
        .frame(width: 380)
        .task {
            try? await Task.sleep(for: .seconds(1))
            ready = true
        }
    }
}
