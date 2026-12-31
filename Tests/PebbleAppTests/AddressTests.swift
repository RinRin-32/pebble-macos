import Foundation
import Testing

@testable import PebbleApp

@Test(arguments: [
    ("pebble.example", "https://pebble.example/"),
    (" https://Pebble.example:8443/login?x=1#y ", "https://Pebble.example:8443/"),
    ("http://localhost:8090", "http://localhost:8090/"),
    ("http://127.0.0.1:8090/", "http://127.0.0.1:8090/"),
])
func accepts(_ text: String, _ url: String) { #expect(PebbleAddress(text)?.url.absoluteString == url) }

@Test(arguments: [
    "", "http://pebble.example", "http://localhost.example", "ftp://pebble.example", "javascript:alert(1)",
    "file:///etc/hosts", "https://user:secret@pebble.example", "https://", "pebble example",
])
func refuses(_ text: String) { #expect(PebbleAddress(text) == nil) }

@Test func sameOriginOnly() throws {
    let a = try #require(PebbleAddress("https://pebble.example"))
    #expect(a.contains(URL(string: "https://PEBBLE.example:443/x")))
    #expect(a.contains(scheme: "https", host: "pebble.example", port: 0))
    for other in [
        "http://pebble.example", "https://pebble.example:444", "https://pebble.example.evil.test",
        "https://sub.pebble.example", "https://pebble.example@evil.test",
    ] { #expect(!a.contains(URL(string: other)), "\(other)") }
    #expect(a.deviceSocket.absoluteString == "wss://pebble.example/v1/api/devices/connect")
    #expect(a.originText == "https://pebble.example")
    #expect(PebbleAddress("https://PEBBLE.example:443")?.originText == "https://pebble.example")
    #expect(PebbleAddress("http://localhost:8090")?.originText == "http://localhost:8090")
}

@Test func cookieOfThisHostOnly() throws {
    let a = try #require(PebbleAddress("https://pebble.example"))
    #expect(a.ownsCookie(domain: "pebble.example", secure: true))
    #expect(!a.ownsCookie(domain: ".example", secure: true))
    #expect(!a.ownsCookie(domain: "other.example", secure: true))
    let local = try #require(PebbleAddress("http://localhost:8099"))
    #expect(local.ownsCookie(domain: "localhost", secure: false))
    #expect(!local.ownsCookie(domain: "localhost", secure: true))
}

@Test func onlyPebblesOwnPageMayRecord() throws {
    let a = try #require(PebbleAddress("https://pebble.example"))
    #expect(a.mayCapture(scheme: "https", host: "pebble.example", port: 0, mainFrame: true))
    #expect(!a.mayCapture(scheme: "https", host: "pebble.example", port: 0, mainFrame: false))
    #expect(!a.mayCapture(scheme: "https", host: "other.example", port: 0, mainFrame: true))
    #expect(!a.mayCapture(scheme: "http", host: "pebble.example", port: 0, mainFrame: true))
}

@Test func navigation() throws {
    var p = NavigationPolicy(address: try #require(PebbleAddress("https://pebble.example")))
    func url(_ s: String) -> URL { URL(string: s)! }
    #expect(p.decide(url("https://pebble.example/a"), mainFrame: true) == .allow)
    #expect(p.decide(url("https://other.test/"), mainFrame: true) == .openInBrowser)
    #expect(p.decide(url("https://other.test/"), mainFrame: false) == .allow)
    #expect(p.decide(url("blob:https://pebble.example/1"), mainFrame: true) == .allow)
    #expect(p.decide(url("blob:https://other.test/1"), mainFrame: true) == .cancel)
    #expect(p.decide(url("mailto:a@b.test"), mainFrame: true) == .openInBrowser)
    for bad in ["file:///etc/hosts", "tel:1", "ssh://x"] {
        #expect(p.decide(url(bad), mainFrame: true) == .cancel)
    }
}

@Test func signInAtAnotherSiteStaysInTheWindow() throws {
    var p = NavigationPolicy(address: try #require(PebbleAddress("https://pebble.example")))
    let provider = URL(string: "https://login.test/authorize")
    let start = URL(string: "https://pebble.example/v1/api/auth/oidc/authorize")
    #expect(p.decide(start, mainFrame: true) == .allow)
    #expect(p.decide(provider, mainFrame: true) == .allow)
    #expect(p.decide(URL(string: "http://login.test/"), mainFrame: true) == .cancel)
    #expect(p.decide(URL(string: "https://pebble.example/"), mainFrame: true) == .allow)
    #expect(p.decide(provider, mainFrame: true) == .openInBrowser)
}

@Test func backoffGrowsToAMinute() {
    var b = Backoff()
    #expect((0..<8).map { _ in b.delay(spread: 1) } == [1, 2, 4, 8, 16, 32, 60, 60].map { .seconds($0) })
    b.reset()
    #expect(b.delay(spread: 1) == .seconds(1))
}
