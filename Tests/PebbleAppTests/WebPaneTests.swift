import AppKit
import Foundation
import Network
import PebbleKit
import Testing
import WebKit
import os

@testable import PebbleApp

/// A few pages on localhost.
final class PageServer: Sendable {
    private let listener: NWListener
    static let home = """
        <title>home</title><a id=out href="https://example.invalid/">out</a>
        <a id=new target=_blank href="/second">new</a><a id=file href="/file">file</a>
        <a id=save download="note.txt" href="/second">save</a>
        <a id=filenew target=_blank href="/file">file</a>
        <a id=outnew target=_blank href="https://example.invalid/new">out</a>
        """

    init(port: NWEndpoint.Port = .any) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters, on: port)
        let queue = DispatchQueue(label: "pages")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let path =
                    String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first ?? "/"
                var status = "200 OK"
                var headers = "Content-Type: text/html\r\n"
                var body = Self.home
                switch path {
                case "/second": body = "<title>second</title>"
                case "/file":
                    headers = "Content-Type: text/plain\r\nContent-Disposition: attachment; filename=\"note.txt\"\r\n"
                    body = "a file"
                case "/dark": body = "<title>dark</title><body style='background:#0e1013'>"
                case "/light": body = "<title>light</title><body style='background:#f7f7f4'>"
                case _ where path.hasPrefix("/waits"):
                    let color = path.split(separator: "-").last ?? ""
                    body = "<title>waits</title><body style='background:#\(color)'>A page<img src=/never>"
                case "/unstyled": body = "<title>unstyled</title><link rel=stylesheet href=/never><body>A page"
                case "/never": return
                case "/down": status = "502 Bad Gateway"
                default: headers += "Set-Cookie: turnstone_auth_console=t; Path=/; HttpOnly\r\n"
                }
                let text =
                    "HTTP/1.1 \(status)\r\n\(headers)Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(
                    content: Data(text.utf8), isComplete: true,
                    completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { done.resume() } }
            listener.start(queue: queue)
        }
    }

    /// Returns when the port is free.
    func stop() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .cancelled = $0 { done.resume() } }
            listener.cancel()
        }
    }
    var port: NWEndpoint.Port { listener.port! }
    var address: PebbleAddress { PebbleAddress("http://localhost:\(port.rawValue)")! }
}

@MainActor @Suite(.serialized)
struct WebPaneTests {
    final class Opened { var urls: [String] = [] }
    let opened = Opened()

    func pane(_ address: PebbleAddress) -> WebPane {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let pane = WebPane(address: address, configuration: configuration)
        pane.openInBrowser = { [opened] in opened.urls.append($0.absoluteString) }
        return pane
    }

    /// `real`: a person clicked. Otherwise a script did.
    func click(_ id: String, in pane: WebPane, real: Bool = true) {
        if real, let view = pane.webView as? ClickNotingWebView {
            view.clickLasts = .seconds(60)
            view.noteClick()
        }
        pane.webView.evaluateJavaScript("document.getElementById('\(id)').click()", completionHandler: nil)
    }

    /// The page can be dark while the Mac is light: then the window is dark as well,
    /// and the page still hears what the Mac looks like.
    @Test func theTitleBarRunsIntoThePage() async throws {
        let server = try await PageServer()
        let pane = pane(server.address)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = pane.view
        pane.dress(window)
        #expect(window.titlebarAppearsTransparent && window.backgroundColor == .page)
        #expect(!pane.hasDrawn && pane.webView.alphaValue == 0)

        let isDarkMac = NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        for (path, bar, isDark) in [("dark", PageLook.dark.bar, true), ("light", PageLook.light.bar, false)] {
            pane.webView.load(URLRequest(url: server.address.url.appending(path: path)))
            #expect(await eventually { window.backgroundColor == .hex(bar) })
            #expect(pane.hasDrawn && pane.webView.alphaValue == 1)
            let wanted: NSAppearance.Name? = isDark == isDarkMac ? nil : isDark ? .darkAqua : .aqua
            #expect(window.appearance?.name == wanted)
            #expect((pane.webView.appearance != nil) == (wanted != nil))
        }

        // The light page is there. Without a pause in between, nobody else sees this.
        let app = NSApplication.shared
        let before = app.appearance
        app.appearance = NSAppearance(named: .darkAqua)
        #expect(window.appearance?.name == .aqua && pane.webView.appearance?.name == .darkAqua)
        app.appearance = NSAppearance(named: .aqua)
        #expect(window.appearance == nil && pane.webView.appearance == nil)
        app.appearance = before

        pane.webView.load(URLRequest(url: server.address.url.appending(path: "down")))
        #expect(await eventually { pane.problem != nil })
        #expect(window.backgroundColor == .page && window.appearance == nil)
        pane.close()
        window.takeOffPage()
        #expect(!window.titlebarAppearsTransparent && window.backgroundColor == .windowBackgroundColor)
    }

    @Test func linksToOtherSitesLeaveTheWindow() async throws {
        let server = try await PageServer()
        let pane = pane(server.address)
        pane.load()
        #expect(await eventually { pane.webView.title == "home" })
        let cookies = await pane.webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let login = try #require(cookies.first { $0.name == DeviceConnection.cookieName })
        #expect(login.value == "t" && server.address.ownsCookie(domain: login.domain, secure: login.isSecure))

        click("out", in: pane)
        #expect(await eventually { opened.urls == ["https://example.invalid/"] })
        click("outnew", in: pane)
        #expect(await eventually { opened.urls.count == 2 })
        #expect(pane.webView.title == "home" && pane.children.isEmpty)

        click("new", in: pane)
        #expect(await eventually { pane.children.values.first?.pane.webView.title == "second" })
        #expect(pane.children.values.first?.window.titlebarAppearsTransparent == true)
        pane.children.values.first?.window.close()
        #expect(pane.children.isEmpty)
        await server.stop()
    }

    /// The colour WebKit starts with, white on a light Mac. A page that has it tells
    /// nothing when it is drawn.
    private func silentColor(_ pane: WebPane) throws -> String {
        let color = try #require(pane.webView.underPageBackgroundColor.usingColorSpace(.sRGB))
        return [color.redComponent, color.greenComponent, color.blueComponent]
            .map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
    }

    @Test func aWhitePageIsShownWhileAPictureHangs() async throws {
        let server = try await PageServer()
        let pane = pane(server.address)
        let url = try server.address.url.appending(path: "waits-\(silentColor(pane))")
        pane.webView.load(URLRequest(url: url))
        #expect(await eventually { pane.webView.alphaValue == 1 })
        #expect(pane.webView.isLoading && pane.webView.title == "waits")
        #expect(await pane.hasPainted())
        pane.close()
        await server.stop()
    }

    @Test func aPageWithoutItsStyleSheetHasNotPainted() async throws {
        let server = try await PageServer()
        let pane = pane(server.address)
        pane.showsAfter = .seconds(600)
        pane.webView.load(URLRequest(url: server.address.url.appending(path: "unstyled")))
        #expect(await eventually { pane.webView.title == "unstyled" })
        #expect(await !pane.hasPainted())
        pane.close()
        await server.stop()
    }

    @Test func aLateTimerDoesNotShowTheNextPage() async throws {
        let server = try await PageServer()
        let pane = pane(server.address)
        // Never during the test: what counts is who ends it.
        pane.showsAfter = .seconds(600)
        func open(_ path: String) { pane.webView.load(URLRequest(url: server.address.url.appending(path: path))) }
        let color = try silentColor(pane)
        open("waits-\(color)")
        #expect(await eventually { pane.showsSoon != nil })
        let first = try #require(pane.showsSoon)
        #expect(!first.isCancelled && !pane.hasDrawn)
        open("waits-again-\(color)")
        #expect(await eventually { pane.showsSoon != first })
        let second = try #require(pane.showsSoon)
        #expect(first.isCancelled && !second.isCancelled)
        open("down")
        #expect(await eventually { pane.problem != nil })
        #expect(second.isCancelled && !pane.hasDrawn)
        pane.close()
        await server.stop()
    }

    @Test func anEmptyWindowFilledByAScriptCanBeSeen() async throws {
        let server = try await PageServer()
        let pane = pane(server.address)
        pane.load()
        #expect(await eventually { pane.webView.title == "home" })
        (pane.webView as? ClickNotingWebView)?.clickLasts = .seconds(60)
        (pane.webView as? ClickNotingWebView)?.noteClick()
        _ = try await pane.webView.evaluateJavaScript("window.open('').document.body.textContent = 'written'; 1")
        let child = try #require(pane.children.values.first).pane
        #expect(try await child.webView.evaluateJavaScript("document.body.textContent") as? String == "written")
        #expect(await eventually { child.webView.alphaValue == 1 })
        pane.close()
        await server.stop()
    }

    @Test func scriptsOpenTheBrowserOnlyAfterAClick() async throws {
        let server = try await PageServer()
        let pane = pane(server.address)
        pane.load()
        #expect(await eventually { pane.webView.title == "home" })
        click("out", in: pane, real: false)
        // Answered after the click above was decided.
        pane.webView.load(URLRequest(url: server.address.url.appending(path: "second")))
        #expect(await eventually { pane.webView.title == "second" })
        #expect(opened.urls.isEmpty)
        await server.stop()
    }

    @Test func windowsTakeOneClickEachAndStayFew() async throws {
        let server = try await PageServer()
        let pane = pane(server.address)
        pane.load()
        #expect(await eventually { pane.webView.title == "home" })
        #expect(!pane.webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        // `window.open` says at once whether it was refused.
        func opens(afterClick: Bool) async throws -> Bool {
            if afterClick { (pane.webView as? ClickNotingWebView)?.noteClick() }
            return try await pane.webView.evaluateJavaScript("window.open('/second') !== null") as? Bool ?? false
        }
        #expect(try await !opens(afterClick: false))
        for _ in 1...WebPane.mostChildren {
            #expect(try await opens(afterClick: true))
            #expect(try await !opens(afterClick: false))
        }
        #expect(try await !opens(afterClick: true))
        #expect(pane.children.count == WebPane.mostChildren)
        click("outnew", in: pane)
        #expect(await eventually { opened.urls == ["https://example.invalid/new"] })
        #expect(pane.children.count == WebPane.mostChildren)

        let windows = pane.children.values.map(\.window)
        pane.close()
        #expect(pane.children.isEmpty && windows.allSatisfy { !$0.isVisible })
        await server.stop()
    }

    /// A page that turns out to be a file, and a link that asks for a download.
    @Test(arguments: [("file", "a file"), ("save", "<title>second</title>")])
    func savesADownload(_ link: String, _ content: String) async throws {
        let server = try await PageServer()
        let pane = pane(server.address)
        let target = FileManager.default.temporaryDirectory.appending(path: "pebble-test-\(UUID().uuidString).txt")
        try Data("old".utf8).write(to: target)
        defer { try? FileManager.default.removeItem(at: target) }
        var suggested = ""
        pane.chooseDestination = {
            suggested = $0
            return target
        }
        pane.load()
        #expect(await eventually { pane.webView.title == "home" })
        click(link, in: pane)
        #expect(await eventually { (try? String(contentsOf: target, encoding: .utf8)) == content })
        #expect(suggested == "note.txt" && pane.problem == nil)
        await server.stop()
    }

    @Test func aDownloadOutlivesItsWindow() async throws {
        let server = try await PageServer()
        let pane = pane(server.address)
        let target = FileManager.default.temporaryDirectory.appending(path: "pebble-test-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: target) }
        // The window closes while the person still chooses the place.
        pane.chooseDestination = { [weak pane] _ in
            for child in pane?.children.values.map(\.window) ?? [] { child.close() }
            return target
        }
        pane.load()
        #expect(await eventually { pane.webView.title == "home" })
        click("filenew", in: pane)
        #expect(await eventually { (try? String(contentsOf: target, encoding: .utf8)) == "a file" })
        #expect(pane.children.isEmpty)
        await server.stop()
    }

    @Test func dialogsAndWindowsNameTheSite() async throws {
        let server = try await PageServer()
        let pane = pane(server.address)
        var shown: [String] = []
        pane.showDialog = {
            shown = [$0.messageText, $0.informativeText]
            return .alertFirstButtonReturn
        }
        pane.load()
        #expect(await eventually { pane.webView.title == "home" })
        #expect(try await pane.webView.evaluateJavaScript("confirm('Sure?')") as? Bool == true)
        #expect(shown == ["localhost", "Sure?"])

        // Signing in at another site, without asking the network for it.
        let signIn = server.address.url.appending(path: "v1/api/auth/oidc/authorize")
        pane.webView.load(URLRequest(url: signIn))
        #expect(await eventually { pane.webView.url == signIn && pane.webView.title == "home" })
        #expect(pane.title == "pebble")
        pane.webView.loadHTMLString("<title>login</title>", baseURL: URL(string: "https://login.example.com/"))
        #expect(await eventually { pane.webView.title == "login" })
        #expect(pane.title == "login.example.com")
        // Its empty window must not look like pebble's.
        (pane.webView as? ClickNotingWebView)?.noteClick()
        #expect(try await pane.webView.evaluateJavaScript("window.open('about:blank') !== null") as? Bool == true)
        let window = try #require(pane.children.values.first?.window)
        #expect(window.title == "login.example.com")
        pane.webView.load(URLRequest(url: server.address.url))
        #expect(await eventually { pane.title == "pebble" })
        #expect(window.title == "login.example.com")
        pane.close()

        (pane.webView as? ClickNotingWebView)?.noteClick()
        #expect(try await pane.webView.evaluateJavaScript("window.open('/second') !== null") as? Bool == true)
        #expect(pane.children.values.first?.window.title == "pebble")
        pane.close()
        await server.stop()

        let address = server.address
        #expect(address.windowTitle(for: address.url) == "pebble")
        #expect(address.windowTitle(for: URL(string: "about:blank")) == nil)
        #expect(address.windowTitle(for: URL(string: "https://login.example.com/a")) == "login.example.com")
    }

    @Test func theShortcutIsOnlyPromisedWhenItWorks() {
        #expect(StopKey.hint(isRegistered: true).contains("press"))
        #expect(StopKey.hint(isRegistered: false).contains("menu bar"))
    }

    @Test func saysWhenPebbleIsAwayAndRetries() async throws {
        var server = try await PageServer()
        let port = server.port
        let pane = pane(server.address)
        await server.stop()
        pane.load()
        #expect(await eventually { pane.problem != nil })
        server = try await PageServer(port: port)
        pane.reload()
        #expect(await eventually { pane.problem == nil && pane.webView.title == "home" })
        pane.webView.load(URLRequest(url: server.address.url.appending(path: "down")))
        #expect(await eventually { pane.problem?.contains("502") == true })
        await server.stop()
    }
}
