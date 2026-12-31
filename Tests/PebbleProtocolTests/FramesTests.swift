import Foundation
import Testing
@testable import PebbleProtocol

private func json(_ text: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

@Test func framesLookLikeTheProtocolDocument() throws {
    let on = DeviceStatus(
        enabled: true, capabilities: ["computer"], permissions: ["screen": true, "accessibility": true])
    let off = DeviceStatus(
        enabled: false, capabilities: [], permissions: ["screen": true, "accessibility": true])
    let cases: [(AppFrame, String)] = [
        (
            .hello(platform: .macos, deviceID: "d", name: "My Mac", appVersion: "0.1.0", status: on),
            #"{"type":"hello","protocol":1,"device_id":"d","name":"My Mac","app_version":"0.1.0","platform":"macos","enabled":true,"capabilities":["computer"],"permissions":{"screen":true,"accessibility":true}}"#
        ),
        (
            .status(off),
            #"{"type":"status","enabled":false,"capabilities":[],"permissions":{"screen":true,"accessibility":true}}"#
        ),
        (.result(id: "r", .success(.object([:]))), #"{"type":"result","id":"r","ok":true,"data":{}}"#),
        (
            .result(id: "r", .failure(DeviceError(.stale, "Look again."))),
            #"{"type":"result","id":"r","ok":false,"error":{"code":"stale","message":"Look again."}}"#
        ),
        (.stopped(chat: "c"), #"{"type":"stopped","session":"c"}"#),
    ]
    for (frame, expected) in cases { #expect(try json(frame.encoded()) == json(expected)) }
}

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
