import AppKit
import PebbleControl
import PebbleKit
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
    /// Nil while pebble's page is shown.
    private var chats: Chats?
    private var showsNative: Bool?
    private static let logins = KeychainLogins(service: Preferences.ownBundleID)
    /// While the native chats are off, nobody expects a question about them.
    private static let quietLogins = KeychainLogins(service: Preferences.ownBundleID, mayAsk: false)
    private lazy var keptLogin = KeptLogin(store: Self.quietLogins)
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
        entries.connect(to: computer, isLocked: { RealMac().isLocked })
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
        keepUpdated { [weak self] in
            guard let self else { return }
            show(native: preferences.nativeChats)
        }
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
            window.wearPage(nil)
            window.contentView = NSHostingView(rootView: WelcomePage { [weak self] in self?.save($0) })
            return
        }
        if preferences.nativeChats {
            showChats(address)
        } else {
            let pane = makePane(address)
            window.contentView = pane.view
            pane.dress(window)
            window.makeFirstResponder(pane.webView)
        }
        readLogin()
    }

    private func makePane(_ address: PebbleAddress) -> WebPane {
        let pane = WebPane(address: address)
        pane.openSettings = { [weak self] in self?.openSettings() }
        self.pane = pane
        pane.load()
        return pane
    }

    private func showChats(_ address: PebbleAddress) {
        let chats = Chats(client: PebbleClient(address: address, store: Self.logins))
        chats.personChanged = { [weak self] in
            self?.pane?.close()
            self?.pane = nil
        }
        chats.loginChanged = { await Self.give($0, to: WKWebsiteDataStore.default().httpCookieStore, for: address) }
        self.chats = chats
        let content = NSHostingController(
            rootView: ChatsView(
                chats: chats, webPage: { [weak self] in (self?.pane ?? self?.makePane(address))?.view ?? NSView() },
                openSettings: { [weak self] in self?.openSettings() }))
        content.sizingOptions = [.minSize]
        let frame = window.frame
        window.styleMask.insert(.fullSizeContentView)
        window.contentViewController = content
        window.setFrame(frame, display: true)
        keepUpdated { [weak self, weak chats] in
            // Ends with these chats.
            guard let self, let chats, chats === self.chats else { return }
            window.titlebarAppearsTransparent = chats.showsWebPage
        }
    }

    /// The web page and the connection of this Mac use the login of the chats.
    private static func give(_ login: HTTPCookie?, to cookies: WKHTTPCookieStore, for address: PebbleAddress) async {
        if let login { return await cookies.setCookie(login) }
        for old in await cookies.allCookies()
        where old.name == DeviceConnection.cookieName && address.ownsCookie(domain: old.domain, secure: old.isSecure) {
            await cookies.deleteCookie(old)
        }
    }

    private func clearWindow() {
        // The old page must not write anything back.
        pane?.close()
        (pane, chats) = (nil, nil)
        window.contentViewController = nil
        window.contentView = nil
        window.toolbar = nil
        window.styleMask.remove(.fullSizeContentView)
        window.takeOffPage()
        (window.title, window.subtitle) = ("pebble", "")
    }

    private func show(native: Bool) {
        guard native != showsNative else { return }
        showsNative = native
        keptLogin = KeptLogin(store: Self.quietLogins)
        let frame = window.frame
        clearWindow()
        showPebble()
        window.setFrame(frame, display: true)
    }

    private func save(_ address: PebbleAddress) {
        guard address != preferences.address else { return }
        let old = chats?.client
        clearWindow()
        Task {
            // Before the new client: what the old one still hears is dropped then.
            try? await old?.signOut()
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
            if let chats {
                chats.follow(webLogin: login?.value)
            } else if !preferences.nativeChats, let address {
                keptLogin.follow(webLogin: login?.value, at: address)
            }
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
            let typedAddress = TypedAddress()
            let content = NSHostingController(
                rootView: SettingsView(
                    preferences: preferences, computer: computer, entries: entries, connection: connection,
                    permissions: permissions, hasStopKey: stopKey?.isRegistered ?? false,
                    typedAddress: typedAddress,
                    saveAddress: { [weak self] in self?.save($0) },
                    showTitle: { [weak self] in self?.settingsWindow?.title = $0 }))
            let window = NSWindow(contentViewController: content)
            window.title = SettingsSection.general.rawValue
            window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
            window.setContentSize(NSSize(width: 760, height: 600))
            window.isReleasedWhenClosed = false
            window.center()
            typedAddress.forget(whenCloses: window)
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc func newChat() {
        chats?.showsWebPage = false
        chats?.place = .new
        openPebble()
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

extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(newChat): chats?.signIn == .done
        case #selector(reloadPage), #selector(actualSize), #selector(zoomIn), #selector(zoomOut):
            chats == nil || chats?.showsWebPage == true
        default: true
        }
    }
}

extension AppDelegate: WKHTTPCookieStoreObserver {
    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { readLogin() }
}
