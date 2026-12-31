import Foundation
import Testing

@testable import PebbleProtocol

@Test func readsPebblesFrames() {
    let now = ContinuousClock.now
    #expect(PebbleFrame(#"{"type":"welcome","protocol":1,"new":[1.5,null]}"#) == .welcome(version: 1))
    #expect(PebbleFrame(#"{"type":"cancel","id":"r"}"#) == .cancel(id: "r"))
    #expect(
        PebbleFrame(
            #"{"type":"request","id":"r","session":{"id":"c","title":"T"},"action":"observe","params":{"app":"a"},"timeout_ms":30000}"#,
            now: now)
            == .request(
                DeviceRequest(
                    id: "r", session: .init(id: "c", title: "T"), action: .observe,
                    params: .object(["app": .string("a")]), deadline: now + .seconds(30))))
}

@Test(arguments: [
    #"{"type":"request","id":"r","session":{"id":"c"},"action":"format_disk"}"#,
    #"{"type":"request","id":"r","action":"observe"}"#,
    #"{"type":"surprise","id":"r"}"#,
])
func unknownThingsKeepTheirID(_ text: String) { #expect(PebbleFrame(text) == .unknown(id: "r")) }

@Test func brokenTextIsUnknown() { #expect(PebbleFrame("{") == .unknown(id: nil)) }

@Test func approvesIsOnlySentWhenTrue() throws {
    for approves in [true, false] {
        let status = DeviceStatus(enabled: true, capabilities: [], permissions: [:], approves: approves)
        let sent = try JSONDecoder().decode(JSONValue.self, from: Data(AppFrame.status(status).encoded().utf8))
        #expect(sent["approves"] == (approves ? .bool(true) : nil))
    }
}

@Test func anEmptyIDIsNoRequest() {
    let text = #"{"type":"request","id":"","session":{"id":"c"},"action":"observe"}"#
    #expect(PebbleFrame(text) == .unknown(id: nil))
}

@Test func deepWideAndLongFramesAreNotDecoded() {
    func frame(_ params: String) -> PebbleFrame {
        PebbleFrame(#"{"type":"request","id":"r","session":{"id":"c"},"action":"type","params":{"p":\#(params)}}"#)
    }
    func isRead(_ params: String) -> Bool { if case .request = frame(params) { true } else { false } }
    #expect(isRead(#""[[[[{{{{,,,, \\\" [[ ""#))
    #expect(isRead("\"" + String(repeating: "[,", count: 50_000) + "\""))
    #expect(!isRead(String(repeating: "[", count: 20) + String(repeating: "]", count: 20)))
    #expect(!isRead("[" + String(repeating: "0,", count: 6_000) + "0]"))
    #expect(!isRead("\"" + String(repeating: "x", count: maxIncomingFrameBytes) + "\""))
}

@Test func titlesArePlain() {
    #expect(ChatSession.plainTitle("  a\n\n\u{202E}b\tc\u{2028}d\u{200B}\u{7} ") == "a b c d")
    #expect(ChatSession.plainTitle(String(repeating: "é", count: 500)).count <= 60)
    #expect(ChatSession.plainTitle("旅行の計画 🗺") == "旅行の計画 🗺")
    let frame = PebbleFrame(
        #"{"type":"request","id":"r","session":{"id":"c","title":"x\ny"},"action":"observe"}"#)
    guard case .request(let request) = frame else { return #expect(Bool(false)) }
    #expect(request.session.title == "x y")
}
