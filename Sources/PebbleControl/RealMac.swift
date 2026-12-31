import AppKit
import PebbleProtocol
import ScreenCaptureKit

public struct RealMac: MacSystem {
    /// Also true while another user is at the screen, or when it cannot be told.
    public var isLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
            session[kCGSessionOnConsoleKey as String] as? Bool == true
        else { return true }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// Only looks. Asking for them is up to the app.
    public var permissions: Permissions {
        Permissions(screen: CGPreflightScreenCaptureAccess(), accessibility: AXIsProcessTrusted())
    }

    public func apps() -> [InstalledApp] {
        var found: [String: InstalledApp] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier else { continue }
            found[id.lowercased()] = InstalledApp(
                AppInfo(bundleID: id, name: app.localizedName ?? id), running: true)
        }
        let files = FileManager.default
        let folders = [
            "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
            files.homeDirectoryForCurrentUser.path + "/Applications",
        ]
        for folder in folders {
            for name in (try? files.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".app") {
                guard let id = Bundle(path: "\(folder)/\(name)")?.bundleIdentifier, found[id.lowercased()] == nil
                else { continue }
                found[id.lowercased()] = InstalledApp(
                    AppInfo(bundleID: id, name: files.displayName(atPath: "\(folder)/\(name)")), running: false)
            }
        }
        return found.values.sorted { $0.info.name.localizedStandardCompare($1.info.name) == .orderedAscending }
    }

    public func process(bundleID: String) -> MacProcess? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first { !$0.isTerminated }.flatMap(Self.process)
    }

    public func process(pid: pid_t) -> MacProcess? {
        NSRunningApplication(processIdentifier: pid).flatMap(Self.process)
    }

    private static func process(_ app: NSRunningApplication) -> MacProcess? {
        guard !app.isTerminated, let id = app.bundleIdentifier else { return nil }
        return MacProcess(pid: app.processIdentifier, bundleID: id, launched: app.launchDate)
    }

    public var webHandlers: Set<String> {
        let apps = NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!)
        return Set(apps.compactMap { Bundle(url: $0)?.bundleIdentifier })
    }

    public func isInFront(_ pid: pid_t) -> Bool { NSRunningApplication(processIdentifier: pid)?.isActive ?? false }

    public func root(of pid: pid_t) -> AXNode { AXNode(AXUIElementCreateApplication(pid)) }

    public func windows(of pid: pid_t) -> [ScreenWindow] {
        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
        return (list as? [[String: Any]] ?? []).compactMap { info in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
                let id = info[kCGWindowNumber as String] as? CGWindowID,
                let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds)
            else { return nil }
            return ScreenWindow(
                id: id, frame: frame, title: info[kCGWindowName as String] as? String,
                onScreen: info[kCGWindowIsOnscreen as String] as? Bool ?? false,
                isMenu: info[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)))
        }
    }

    public func picture(of id: CGWindowID, pid: pid_t, scale: Scale) async throws -> Data {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == id }),
            window.owningApplication?.processID == pid
        else { throw DeviceError(.stale, "The window changed. Look again.") }
        let configuration = SCStreamConfiguration()
        configuration.width = scale.width
        configuration.height = scale.height
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
        guard
            let jpeg = NSBitmapImageRep(cgImage: image)
                .representation(using: .jpeg, properties: [.compressionFactor: 0.7])
        else { throw DeviceError(.failed, "The picture could not be made.") }
        return jpeg
    }

    public func send(_ event: InputEvent, to pid: pid_t) throws {
        switch event {
        case .click(let point, let window, let button, let number):
            try Events.click(point, window: window, pid: pid, button: button, number: number)
        case .scroll(let point, let window, let direction):
            try Events.scroll(point, window: window, pid: pid, direction: direction)
        case .key(let combo): try Events.key(combo, pid: pid)
        case .text(let text): try Events.text(text, pid: pid)
        }
    }

    public func pause(milliseconds: Int) { usleep(UInt32(milliseconds) * 1000) }
}
