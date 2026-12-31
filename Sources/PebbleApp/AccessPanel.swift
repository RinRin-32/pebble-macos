import AppKit
import PebbleProtocol
import SwiftUI

/// Asks whether a chat may use an app: once, always, or no.
@MainActor
final class AccessPanel {
    private(set) var panel: NSPanel?
    private var reply: CheckedContinuation<AccessAnswer, Never>?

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
                app: app, icon: AppLookup.icon(app.bundleID), chat: chat.title,
                answer: { [weak self] in self?.answer($0) }))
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
    let answer: (AccessAnswer) -> Void
    /// A click meant for something else must not land on Allow.
    @State private var ready = false

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: icon).resizable().frame(width: 56, height: 56).accessibilityHidden(true)
            Text("Allow pebble to use \(app.name)?").font(.headline)
            Text("The chat “\(chat.isEmpty ? "Untitled" : chat)” wants to see and use its window.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .lineLimit(4)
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
            try? await Task.sleep(for: .seconds(1))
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
