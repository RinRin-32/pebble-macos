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
