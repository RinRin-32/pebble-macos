import AppKit
import PebbleProtocol
import SwiftUI

/// What the agent got last from this Mac.
struct LiveView: Equatable {
    var chat: String
    var app: AppInfo
    /// The last thing it did, and how many acts that makes.
    var action: Action
    var step: Int
    /// The JPEG the agent got. Kept until the next one, in memory only.
    var picture: Data?
    /// Another one for each answer, also when nothing else changed.
    var number = 0

    var text: String {
        let did =
            switch action {
            case .open: "opened the app"
            case .click: "clicked"
            case .type: "typed"
            case .key: "pressed keys"
            case .scroll: "scrolled"
            default: "looked"
            }
        return step == 0 ? "Looked at the window" : "Step \(step): \(did)"
    }
}

/// Where the panel goes. Places count from the bottom left, as in AppKit.
struct LivePlace: Equatable {
    var frame: CGRect
    /// No free place: then every click has to pass through the panel.
    var isOverApp: Bool

    /// Stays where it is if that is free, else goes to the first free corner.
    static func find(size: CGSize, now: CGRect?, screens: [CGRect], avoiding app: [CGRect]) -> LivePlace {
        func isFree(_ frame: CGRect) -> Bool {
            !app.contains { $0.insetBy(dx: -margin, dy: -margin).intersects(frame) }
        }
        if let now, screens.contains(where: { $0.contains(now) }), isFree(now) {
            return LivePlace(frame: now, isOverApp: false)
        }
        let corners = screens.flatMap { screen in
            let inner = screen.insetBy(dx: margin, dy: margin)
            return [
                (inner.maxX - size.width, inner.minY), (inner.maxX - size.width, inner.maxY - size.height),
                (inner.minX, inner.minY), (inner.minX, inner.maxY - size.height),
            ].map { CGRect(origin: CGPoint(x: $0.0, y: $0.1), size: size) }
        }
        let free = corners.first(where: isFree)
        return LivePlace(frame: free ?? corners.first ?? CGRect(origin: .zero, size: size), isOverApp: free == nil)
    }
    private static let margin: CGFloat = 12
}

/// A small panel over everything while a chat uses an app. It shows the picture
/// the agent got; nothing is captured for it.
@MainActor
final class LivePanel {
    private(set) var panel: NSPanel?
    private(set) var isOverApp = false
    /// Closed by the person, until the chats have finished.
    private var isHidden = false
    private var live: LiveView?
    private var drawn: LiveView?
    private var lastStep = ContinuousClock.now
    private var timer: Timer?
    /// Without a new step it closes after this long. The next one brings it back.
    private let quiet: Duration
    private let stop: () -> Void
    private let screens: () -> [CGRect]
    private let windows: @MainActor (AppInfo) -> [CGRect]
    static let size = CGSize(width: 300, height: 250)

    init(
        quiet: Duration = .seconds(60), stop: @escaping () -> Void,
        screens: @escaping () -> [CGRect] = { NSScreen.screens.map(\.visibleFrame) },
        windows: @escaping @MainActor (AppInfo) -> [CGRect] = LivePanel.windows
    ) {
        self.quiet = quiet
        self.stop = stop
        self.screens = screens
        self.windows = windows
    }

    func show(_ live: LiveView?) {
        guard let live else {
            isHidden = false
            return close()
        }
        guard !isHidden else { return }
        self.live = live
        lastStep = .now
        if panel == nil {
            panel = makePanel()
            // macOS does not tell when a window of another app moves.
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() }
            }
        }
        draw()
    }

    /// Once a second: gone after a while, and never left over the app.
    func check() {
        guard panel != nil else { return }
        if lastStep.duration(to: .now) >= quiet { close() } else { draw() }
    }

    private func draw() {
        guard let panel, let live else { return }
        let place = LivePlace.find(
            size: Self.size, now: panel.isVisible ? panel.frame : nil, screens: screens(), avoiding: windows(live.app))
        guard live != drawn || place.frame != panel.frame || place.isOverApp != isOverApp || !panel.isVisible else {
            return
        }
        drawn = live
        isOverApp = place.isOverApp
        panel.ignoresMouseEvents = place.isOverApp
        let content = LiveContent(live: live, canClick: !place.isOverApp, stop: stop) { [weak self] in self?.hide() }
        if let view = panel.contentView as? FirstClickHostingView<LiveContent> {
            view.rootView = content
        } else {
            panel.contentView = FirstClickHostingView(rootView: content)
        }
        panel.setFrame(place.frame, display: true)
        panel.orderFrontRegardless()
    }

    func hide() {
        isHidden = true
        close()
    }

    private func close() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
        (live, drawn) = (nil, nil)
    }

    private func makePanel() -> NSPanel {
        let panel = SilentPanel(
            contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // Older macOS leaves it out of pictures of the screen. Newer ones may
        // not: nothing here relies on it, see docs/SAFETY.md, rule 5.
        panel.sharingType = .none
        return panel
    }

    /// The windows of this app on the screen. Needs no permission.
    static func windows(of app: AppInfo) -> [CGRect] {
        let pids = Set(
            NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).map(\.processIdentifier))
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        let height = NSScreen.screens.first?.frame.height ?? 0
        return list.compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds)
            else { return nil }
            return flipped(frame, height: height)
        }
    }

    /// The window list counts from the top of the first screen.
    static func flipped(_ frame: CGRect, height: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
    }
}

/// Never takes the keyboard, also not after a click.
private final class SilentPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct LiveContent: View {
    let live: LiveView
    let canClick: Bool
    let stop: () -> Void
    let hide: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(nsImage: AppLookup.icon(live.app.bundleID)).resizable().frame(width: 18, height: 18)
                    .accessibilityHidden(true)
                Text(verbatim: live.app.name).font(.headline).lineLimit(1)
                Spacer()
                if canClick {
                    Button("Hide", systemImage: "xmark", action: hide).labelStyle(.iconOnly).buttonStyle(.borderless)
                        .help("Hide until the agent uses this Mac again")
                }
            }
            Group {
                if let picture = live.picture.flatMap(NSImage.init(data:)) {
                    Image(nsImage: picture).resizable().scaledToFit()
                        .accessibilityLabel("The window as the agent sees it")
                } else {
                    Text("No picture yet").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.quaternary, in: .rect(cornerRadius: 6))
            HStack {
                Text(live.text).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if canClick {
                    Button("Stop", role: .destructive, action: stop).foregroundStyle(.red)
                } else {
                    Text("Stop is in the menu bar").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(width: LivePanel.size.width, height: LivePanel.size.height)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
    }
}
