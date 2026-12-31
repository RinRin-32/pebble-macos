import Foundation
import PebbleKit
import Testing

@testable import PebbleApp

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
