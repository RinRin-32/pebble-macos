import AppKit
import PebbleControl
import PebbleProtocol
import SwiftUI
import WebKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let preferences = Preferences()
    private let permissions = SystemPermissions()
    private let questions = QuestionPanel()
    private let touchID = TouchID()
    private lazy var computer = ComputerUse(preferences: preferences, authenticator: touchID)
    private let entries = Entries(store: EventKitStore())
    private var entryTimer: Timer?
    private lazy var connection = DeviceConnection(
        computer: computer, deviceID: preferences.deviceID,
        name: Host.current().localizedName ?? "Mac",
        appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
        status: status)
    private var stopKey: StopKey?
    private var statusMenu: StatusMenu?
    private lazy var livePanel = LivePanel { [computer] in computer.stop() }
    private var pane: WebPane?
    private var settingsWindow: NSWindow?

    private lazy var window: NSWindow = {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "pebble"
        window.minSize = NSSize(width: 420, height: 400)
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("pebble")
        return window
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMainMenu()
        computer.askPerson = { [questions] in await questions.ask($0, $1, canBeAlways: $2) }
        computer.showSaved = { [questions] in await questions.confirm($0) }
        computer.showAction = { [questions] action, chat in await questions.show(action, chat) }
        computer.start(Control.make)
        let service = EntryService(
            store: entries.store, isLocked: { RealMac().isLocked },
            access: { @MainActor [entries] in entries.access })
        computer.handleEntry = { await service.handle($0) }
        entries.accessReduced = { [computer] in computer.endEntry(.reduced) }
        entryTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [entries] _ in
            MainActor.assumeIsolated {
                // Nothing to look for while both are off.
                if entries.access.hasEntries { Task { await entries.refresh(lists: false) } }
            }
        }
        entryTimer?.fire()
        let stopKey = StopKey { [computer] in computer.stop() }
        self.stopKey = stopKey
        statusMenu = StatusMenu(
            preferences: preferences, computer: computer, permissions: permissions, stopKey: stopKey,
            openPebble: { [weak self] in self?.openPebble() },
            openSettings: { [weak self] in self?.openSettings() })

        keepUpdated { [weak self] in
            guard let self else { return }
            livePanel.show(preferences.showsLive ? computer.live : nil)
        }
        connection.loginEnded = { [weak self] in self?.readLogin() }
        WKWebsiteDataStore.default().httpCookieStore.add(self)
        keepUpdated { [weak self] in
            guard let self else { return }
            connection.update(status: status)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        showPebble()
        openPebble()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { openPebble() }
        return true
    }

    private var status: DeviceStatus {
        DeviceStatus(
            computerIsOn: computer.isOn, screen: permissions.screen, accessibility: permissions.accessibility,
            approves: touchID.isAvailable, entries: entries.access, granted: entries.granted)
    }

    // MARK: Pebble

    private func showPebble() {
        guard let address = preferences.address else {
            window.contentView = NSHostingView(rootView: WelcomePage { [weak self] in self?.save($0) })
            return
        }
        let pane = WebPane(address: address)
        pane.openSettings = { [weak self] in self?.openSettings() }
        self.pane = pane
        window.contentView = pane.view
        window.makeFirstResponder(pane.webView)
        pane.load()
        readLogin()
    }

    private func save(_ address: PebbleAddress) {
        guard address != preferences.address else { return }
        // The old page must not write anything back.
        pane?.close()
        pane = nil
        window.contentView = nil
        Task {
            await AddressChange.run(
                to: address, computer: computer, entries: entries, connection: connection,
                store: WKWebsiteDataStore.default())
            showPebble()
        }
    }

    private func readLogin() {
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self else { return }
            let address = preferences.address
            let login = cookies.first {
                $0.name == DeviceConnection.cookieName && !$0.value.isEmpty
                    && address?.ownsCookie(domain: $0.domain, secure: $0.isSecure) == true
                    && ($0.expiresDate ?? .distantFuture) > .now
            }
            connection.update(address: address, cookie: login?.value)
        }
    }

    @objc private func didWake() { connection.wake() }

    // MARK: Menus

    @objc func openPebble() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc func openSettings() {
        if settingsWindow == nil {
            let window = NSWindow(
                contentViewController: NSHostingController(
                    rootView: SettingsView(
                        preferences: preferences, computer: computer, entries: entries, connection: connection,
                        permissions: permissions, hasStopKey: stopKey?.isRegistered ?? false,
                        saveAddress: { [weak self] in self?.save($0) })))
            window.title = "Settings"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            // The sections reach up to the window's buttons.
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.setContentSize(NSSize(width: 860, height: 620))
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc func reloadPage() { pane?.reload() }
    @objc func actualSize() { pane?.webView.pageZoom = 1 }
    @objc func zoomIn() { zoom(by: 1.1) }
    @objc func zoomOut() { zoom(by: 1 / 1.1) }
    private func zoom(by factor: CGFloat) {
        guard let webView = pane?.webView else { return }
        webView.pageZoom = min(max(webView.pageZoom * factor, 0.5), 3)
    }
}

extension AppDelegate: WKHTTPCookieStoreObserver {
    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { readLogin() }
}
