import AppKit
import PebbleProtocol
import ScreenCaptureKit

public struct RealMac: MacSystem {
    /// Who signed this app is read now: an update can replace it while it runs.
    public init() { _ = Self.own }

    /// Also true while another user is at the screen, or when it cannot be told.
    public var isLocked: Bool { Self.isLocked(CGSessionCopyCurrentDictionary() as? [String: Any]) }

    static func isLocked(_ session: [String: Any]?) -> Bool {
        guard let session, session[kCGSessionOnConsoleKey as String] as? Bool == true else { return true }
        guard let locked = session["CGSSessionScreenIsLocked"] else { return false }
        return locked as? Bool ?? true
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

    public func signer(bundleID: String) -> String? { Self.place(of: bundleID).flatMap(AppSigner.of) }
    public func signer(of pid: pid_t) -> String? { AppSigner.of(process: pid) }

    public var ownPid: pid_t { getpid() }
    public var ownSigner: String? { Self.own }
    private static let own = nameable(AppSigner.of(process: getpid()))
    /// Many apps are signed by Apple, so that says nothing about this one.
    static func nameable(_ signer: String?) -> String? { signer == "apple" ? nil : signer }

    /// Where the running app lies, or the one macOS would open.
    private static func place(of bundleID: String) -> URL? {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.bundleURL
        guard let url = running ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
            Self.isApp(bundleID, at: url)
        else { return nil }
        return url
    }

    public func open(bundleID: String) -> Bool {
        guard let url = Self.place(of: bundleID) else { return false }
        // Whether it worked shows in its window. macOS may ask the person first.
        NSWorkspace.shared.openApplication(at: url, configuration: Self.inBackground, completionHandler: nil)
        return true
    }

    /// Whether the app at this place is the one that was meant. macOS may
    /// offer another one, or something else may lie there by now.
    static func isApp(_ bundleID: String, at url: URL) -> Bool {
        Bundle(url: url)?.bundleIdentifier?.lowercased() == bundleID.lowercased()
    }

    static var inBackground: NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        return configuration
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

    /// Hidden windows too: one of them could be mistaken for the one in front.
    static let windowOptions: CGWindowListOption = [.optionAll, .excludeDesktopElements]

    public func windows(of pid: pid_t) -> [ScreenWindow] {
        let list = CGWindowListCopyWindowInfo(Self.windowOptions, kCGNullWindowID)
        return Self.windows(of: pid, in: list as? [[String: Any]] ?? [])
    }

    static func windows(of pid: pid_t, in list: [[String: Any]]) -> [ScreenWindow] {
        list.compactMap { info in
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

    /// The window with this id, if it still belongs to this process.
    static func pick<Window>(
        _ id: CGWindowID, ownedBy pid: pid_t, from windows: [Window],
        _ info: (Window) -> (id: CGWindowID, owner: pid_t?)
    ) -> Window? {
        windows.first { info($0).id == id && info($0).owner == pid }
    }

    public func picture(of id: CGWindowID, pid: pid_t, scale: Scale) async throws -> Data {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let picked = Self.pick(id, ownedBy: pid, from: content.windows) {
            ($0.windowID, $0.owningApplication?.processID)
        }
        guard let window = picked else { throw DeviceError(.stale, "The window changed. Look again.") }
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
