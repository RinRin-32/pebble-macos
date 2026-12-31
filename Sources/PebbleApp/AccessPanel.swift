import AppKit
import PebbleProtocol
import SwiftUI

/// Asks whether a chat may use an app: once, always, or no.
@MainActor
final class AccessPanel {
    private(set) var panel: NSPanel?
    private var reply: CheckedContinuation<AccessAnswer, Never>?
    /// A click meant for something else must not land on Allow.
    private let wait: Duration
    private var readyAt = ContinuousClock.now

    init(wait: Duration = .seconds(1)) { self.wait = wait }

    func ask(_ app: AppInfo, _ chat: ChatSession) async -> AccessAnswer {
        await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                answer(.no)
                guard !Task.isCancelled else { return reply.resume(returning: .no) }
                self.reply = reply
                show(app, chat)
            }
        } onCancel: {
            Task { @MainActor in self.answer(.no) }
        }
    }

    /// A button was pressed.
    func choose(_ answer: AccessAnswer) {
        guard answer == .no || .now >= readyAt else { return }
        self.answer(answer)
    }

    private func answer(_ answer: AccessAnswer) {
        panel?.orderOut(nil)
        panel = nil
        reply?.resume(returning: answer)
        reply = nil
    }

    private func show(_ app: AppInfo, _ chat: ChatSession) {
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
        let view = FirstClickHostingView(
            rootView: AccessQuestion(
                app: app, icon: AppLookup.icon(app.bundleID), chat: chat.shownTitle, wait: wait,
                answer: { [weak self] in self?.choose($0) }))
        panel.contentView = view
        panel.setContentSize(view.fittingSize)
        panel.center()
        panel.orderFrontRegardless()
        readyAt = .now + wait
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
    let wait: Duration
    let answer: (AccessAnswer) -> Void
    @State private var ready = false

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: icon).resizable().frame(width: 56, height: 56).accessibilityHidden(true)
            Text("Allow pebble to use \(app.name)?").font(.headline)
            Text("An agent wants to see and use the window of this app.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            // The title is pebble's: on its own line, never part of our sentence.
            HStack {
                Text("Chat title:").foregroundStyle(.secondary)
                Text(verbatim: chat).italic().lineLimit(1).truncationMode(.tail)
            }
            .font(.callout).padding(.horizontal, 10).padding(.vertical, 6)
            .background(.quaternary, in: .rect(cornerRadius: 6))
            Text(app.bundleID).font(.caption).foregroundStyle(.tertiary)
            HStack {
                Button("Don’t Allow") { answer(.no) }
                Button("Always") { answer(.always) }.disabled(!ready)
                Button("Once") { answer(.once) }.disabled(!ready)
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 360)
        .task {
            try? await Task.sleep(for: wait)
            ready = true
        }
    }
}

@MainActor
enum AppLookup {
    static func name(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    static func icon(_ bundleID: String) -> NSImage {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return NSWorkspace.shared.icon(for: .application)
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    /// Lets the person pick an app from the Applications folder.
    static func choose() -> AppInfo? {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(filePath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Block"
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier
        else { return nil }
        return AppInfo(bundleID: id, name: name(id))
    }
}
