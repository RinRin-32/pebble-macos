import Foundation
import Testing

@testable import PebbleKit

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

@Test(arguments: [
    (" ", PebbleAddress.Problem.empty), ("http://pebble.example", .notHTTPS), ("http://localhost.example", .notHTTPS),
    ("ftp://pebble.example", .invalid), ("https://user:secret@pebble.example", .invalid),
])
func tellsWhatIsWrong(_ text: String, _ problem: PebbleAddress.Problem) {
    #expect(throws: problem) { try PebbleAddress(checking: text) }
}

/// Ids come from pebble. None of them may lead to another route or place.
@Test func anIdStaysOneStepOfThePath() {
    func path(_ id: String) -> String? { home.url(["v1", "api", id, "send"])?.absoluteString }
    #expect(path("a1") == "https://pebble.example/v1/api/a1/send")
    #expect(path("../admin") == "https://pebble.example/v1/api/..%2Fadmin/send")
    #expect(path("a?b=1#c") == "https://pebble.example/v1/api/a%3Fb%3D1%23c/send")
    #expect(path("@evil.test") == "https://pebble.example/v1/api/%40evil.test/send")
    for bad in ["", ".", ".."] { #expect(path(bad) == nil) }
    #expect(
        home.url(["x"], query: ["b": "1&c=2", "a": "+ é"])?.absoluteString
            == "https://pebble.example/x?a=%2B%20%C3%A9&b=1%26c%3D2")
}
