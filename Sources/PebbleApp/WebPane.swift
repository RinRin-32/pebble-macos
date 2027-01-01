import AppKit
import PebbleKit
import SwiftUI
import WebKit

/// Pebble's page in a window, with everything a browser would do around it.
@MainActor
final class WebPane: NSObject {
    let view: NSView = PageBackground()
    let webView: WKWebView
    private let clicks: ClickNotingWebView
    var openSettings: () -> Void = {}
    var openInBrowser: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Asks where to save a download. Nil cancels it.
    lazy var chooseDestination: @MainActor (String) async -> URL? = { [weak self] name in
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        guard let window = self?.view.window, await panel.beginSheetModal(for: window) == .OK else { return nil }
        return panel.url
    }
    private let address: PebbleAddress
    private var policy: NavigationPolicy
    private(set) var problem: String?
    private var cover: NSView?
    /// The window whose title bar runs into the page.
    private weak var dressed: NSWindow?
    private var watches: [NSKeyValueObservation] = []
    private var hasArrived = false
    /// Until the page has drawn something, its background is shown, not WebKit's grey.
    private(set) var hasDrawn = false {
        didSet { webView.alphaValue = hasDrawn ? 1 : 0 }
    }
    /// A white page changes no colour, and it may wait long for a picture. So this
    /// long after it arrived we look whether it has drawn something, and again.
    var showsAfter = Duration.seconds(0.5)
    private(set) var showsSoon: Task<Void, Never>?
    /// Windows the page opened, until they are closed.
    static let mostChildren = 3
    private(set) var children: [ObjectIdentifier: (window: NSWindow, pane: WebPane)] = [:]
    /// Finished downloads move from a temporary file to the chosen place.
    private var downloads: [ObjectIdentifier: (temporary: URL, final: URL)] = [:]
    fileprivate var closeWindow: () -> Void = {}
    /// The first pane saves what its windows download: they may close before.
    private weak var opener: WebPane?
    /// Of the window: whose page it shows.
    private(set) var title = "pebble" { didSet { view.window?.title = title } }
    /// Shows a dialog of the page. Without a window it counts as cancelled.
    lazy var showDialog: @MainActor (NSAlert) async -> NSApplication.ModalResponse = { [weak self] alert in
        guard let window = self?.view.window else { return .cancel }
        return await alert.beginSheetModal(for: window)
    }

    init(address: PebbleAddress, configuration: WKWebViewConfiguration? = nil) {
        self.address = address
        policy = NavigationPolicy(address: address)
        let configuration = configuration ?? WKWebViewConfiguration()
        configuration.preferences.isElementFullscreenEnabled = true
        // Pages open windows only after a click.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        clicks = ClickNotingWebView(frame: .zero, configuration: configuration)
        webView = clicks
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        fill(view, with: webView)
        webView.alphaValue = 0
        // WebKit works it out when the page is drawn, and again when that changes.
        watches = [
            webView.observe(\.underPageBackgroundColor) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.pageChangedColor() }
            },
            NSApplication.shared.observe(\.effectiveAppearance) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateWindow() }
            },
        ]
        #if DEBUG
            webView.isInspectable = true
        #endif
    }

    func load() {
        webView.load(URLRequest(url: address.url))
    }

    func reload() {
        if cover == nil && webView.url != nil {
            webView.reload()
        } else {
            retry()
        }
    }

    /// Ends the page and every window it opened.
    func close() {
        for child in Array(children.values) {
            child.pane.close()
            child.window.close()
        }
        webView.stopLoading()
        showsSoon?.cancel()
        (watches, dressed) = ([], nil)
    }

    /// The title bar of this window takes the colour of the page, now and later.
    func dress(_ window: NSWindow) {
        dressed = window
        updateWindow()
    }

    private func pageChangedColor() {
        if hasArrived { hasDrawn = true }
        updateWindow()
    }

    /// Not while a style sheet is on its way: WebKit would show white until then.
    func hasPainted() async -> Bool {
        let look = "performance.getEntriesByType('paint').length > 0"
        return (try? await webView.evaluateJavaScript(look, contentWorld: .defaultClient)) as? Bool ?? false
    }

    /// Only for the page that is there now: the next one ends this.
    private func showSoon() {
        showsSoon?.cancel()
        showsSoon = Task { [weak self, showsAfter] in
            // After ten looks it is shown in any case.
            for _ in 1...10 {
                try? await Task.sleep(for: showsAfter)
                guard !Task.isCancelled, let self else { return }
                if await hasPainted() { break }
            }
            guard !Task.isCancelled, let self else { return }
            hasDrawn = true
            updateWindow()
        }
    }

    private func updateWindow() {
        guard let dressed else { return }
        let look = hasDrawn && problem == nil ? PageLook(page: webView.underPageBackgroundColor) : nil
        dressed.wearPage(look)
        // The page asks its view what the Mac looks like, not the window in its colours.
        webView.appearance = dressed.appearance == nil ? nil : NSApplication.shared.effectiveAppearance
    }

    private func retry() {
        // The page that failed, when it was one of pebble's.
        let url = address.contains(webView.url) ? webView.url! : address.url
        webView.load(URLRequest(url: url))
    }

    private func show(problem: String?) {
        cover?.removeFromSuperview()
        cover = nil
        self.problem = problem
        webView.isHidden = problem != nil
        updateWindow()
        guard let problem else { return }
        showsSoon?.cancel()
        let page = NSHostingView(
            rootView: ProblemPage(
                host: address.host, problem: problem, retry: { [weak self] in self?.retry() },
                settings: { [weak self] in self?.openSettings() }))
        fill(view, with: page)
        cover = page
    }

    private func siteName(of frame: WKFrameInfo) -> String {
        let origin = frame.securityOrigin
        guard !origin.host.isEmpty else { return "Unknown site" }
        var site = URLComponents()
        (site.scheme, site.host) = (origin.protocol, origin.host)
        if origin.port != 0 { site.port = origin.port }
        return address.windowTitle(for: site.url) ?? origin.host
    }

    /// Named after the site that asks: a sign-in page is not pebble.
    private func alert(_ text: String, from host: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = host.isEmpty ? "Unknown site" : host
        alert.informativeText = text
        return alert
    }
}

/// Remembers when the person last clicked or pressed a key in the page. WebKit
/// also calls a click made by a script a click.
final class ClickNotingWebView: WKWebView {
    private var lastClick: ContinuousClock.Instant?
    /// How long a click counts. Longer in tests: a busy Mac takes its time.
    var clickLasts = Duration.seconds(2)

    func noteClick() { lastClick = .now }

    /// True once for each click, shortly after it.
    func useClick() -> Bool {
        defer { lastClick = nil }
        return lastClick.map { $0.duration(to: .now) < clickLasts } ?? false
    }

    override func mouseDown(with event: NSEvent) {
        noteClick()
        super.mouseDown(with: event)
    }
    override func mouseUp(with event: NSEvent) {
        noteClick()
        super.mouseUp(with: event)
    }
    override func otherMouseUp(with event: NSEvent) {
        noteClick()
        super.otherMouseUp(with: event)
    }
    override func keyDown(with event: NSEvent) {
        noteClick()
        super.keyDown(with: event)
    }
    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        noteClick()
        super.didCloseMenu(menu, with: event)
    }
}

/// The page's colour, also before there is a page.
private final class PageBackground: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.page.setFill()
        // Not `dirtyRect`: that may reach into the title bar.
        bounds.fill()
    }
}

extension NSWindow {
    /// Nil: no page yet. The whole window then has the colour the page will have.
    func wearPage(_ look: PageLook?) {
        titlebarAppearsTransparent = true
        backgroundColor = look.map { .hex($0.bar) } ?? .page
        let isDarkMac = NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let differs = look.map { $0.isDark != isDarkMac } ?? false
        // Only then: otherwise the window follows the Mac by itself.
        appearance = differs ? NSAppearance(named: isDarkMac ? .aqua : .darkAqua) : nil
    }

    func takeOffPage() {
        titlebarAppearsTransparent = false
        (backgroundColor, appearance) = (.windowBackgroundColor, nil)
    }
}

@MainActor
func fill(_ outer: NSView, with inner: NSView) {
    inner.frame = outer.bounds
    inner.autoresizingMask = [.width, .height]
    outer.addSubview(inner)
}

extension WebPane: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let url = action.request.url
        // No target frame: a new window, decided in createWebViewWith.
        guard let frame = action.targetFrame else { return .allow }
        switch policy.decide(url, mainFrame: frame.isMainFrame) {
        case .allow: return action.shouldPerformDownload ? .download : .allow
        case .cancel: return .cancel
        case .openInBrowser:
            if let url, clicks.useClick() { openInBrowser(url) }
            return .cancel
        }
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor response: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        let http = response.response as? HTTPURLResponse
        if response.isForMainFrame, let status = http?.statusCode, (502...504).contains(status) {
            show(problem: "The server answered with error \(status).")
            return .cancel
        }
        let disposition = http?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        return !response.canShowMIMEType || disposition.hasPrefix("attachment") ? .download : .allow
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        hasArrived = true
        show(problem: nil)
        showSoon()
        // An empty page keeps the name of the site that opened it.
        if let site = address.windowTitle(for: webView.url) { title = site }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        showsSoon?.cancel()
        hasDrawn = true
        updateWindow()
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) {
        let error = error as NSError
        // Replaced by another navigation, or turned into a download.
        if error.code == NSURLErrorCancelled || (error.domain == "WebKitErrorDomain" && error.code == 102) { return }
        show(problem: error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        show(problem: "The page stopped working.")
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = opener ?? self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = opener ?? self
    }
}

extension WebPane: WKUIDelegate {
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let url = action.request.url
        // One window or browser page for one click.
        guard clicks.useClick() else { return nil }
        let blank = url == nil || url?.absoluteString.isEmpty == true
        // A copy: a new window does not change where this one is.
        var policy = policy
        switch blank ? .allow : policy.decide(url, mainFrame: true) {
        case .cancel: return nil
        case .openInBrowser:
            if let url { openInBrowser(url) }
            return nil
        case .allow: break
        }
        guard children.count < Self.mostChildren else { return nil }
        let pane = WebPane(address: address, configuration: configuration)
        pane.opener = opener ?? self
        pane.openSettings = openSettings
        pane.openInBrowser = openInBrowser
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = pane.view
        pane.dress(window)
        pane.title = address.windowTitle(for: url) ?? siteName(of: action.sourceFrame)
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        pane.closeWindow = { [weak window] in window?.close() }
        children[ObjectIdentifier(window)] = (window, pane)
        return pane.webView
    }

    func webViewDidClose(_ webView: WKWebView) { closeWindow() }

    func webView(
        _ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
        initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
        address.mayCapture(
            scheme: origin.protocol, host: origin.host, port: origin.port, mainFrame: frame.isMainFrame)
            ? .prompt : .deny
    }

    func webView(
        _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo
    ) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = true
        guard let window = view.window else { return nil }
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }

    func webView(
        _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo
    ) async {
        _ = await showDialog(alert(message, from: frame.securityOrigin.host))
    }

    func webView(
        _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo
    ) async -> Bool {
        let alert = alert(message, from: frame.securityOrigin.host)
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        return await showDialog(alert) == .alertFirstButtonReturn
    }

    func webView(
        _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
        initiatedByFrame frame: WKFrameInfo
    ) async -> String? {
        let alert = alert(prompt, from: frame.securityOrigin.host)
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        return await showDialog(alert) == .alertFirstButtonReturn ? field.stringValue : nil
    }
}

extension WebPane: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        children[ObjectIdentifier(window)] = nil
    }
}

extension WebPane: WKDownloadDelegate {
    func download(
        _ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String
    ) async -> URL? {
        guard let final = await chooseDestination(suggestedFilename) else { return nil }
        let temporary = FileManager.default.temporaryDirectory.appending(path: "pebble-\(UUID().uuidString)")
        downloads[ObjectIdentifier(download)] = (temporary, final)
        return temporary
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let (temporary, final) = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        do {
            if FileManager.default.fileExists(atPath: final.path) {
                _ = try FileManager.default.replaceItemAt(final, withItemAt: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: final)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            downloadFailed(error)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        guard let (temporary, _) = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        try? FileManager.default.removeItem(at: temporary)
        downloadFailed(error)
    }

    private func downloadFailed(_ error: any Error) {
        let alert = alert("The file could not be saved. \(error.localizedDescription)", from: address.host)
        Task { _ = await showDialog(alert) }
    }
}
