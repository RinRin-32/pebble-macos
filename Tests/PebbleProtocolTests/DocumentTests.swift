import Foundation
import Testing

@testable import PebbleProtocol

/// docs/PROTOCOL.md and this module must say the same.
private let document: String = {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    return (try? String(contentsOf: root.appending(path: "docs/PROTOCOL.md"), encoding: .utf8)) ?? ""
}()

private func examples(_ heading: String) throws -> [String] {
    let section = try #require(document.components(separatedBy: "\n## \(heading)\n").dropFirst().first)
    let block = try #require(section.components(separatedBy: "```json\n").dropFirst().first)
    let text = try #require(block.components(separatedBy: "\n```").first)
    return text.split(separator: "\n").map(String.init)
}

private func json(_ text: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

@Test func weSendTheDocumentedFrames() throws {
    let on = DeviceStatus(
        enabled: true, capabilities: ["computer"], permissions: ["screen": true, "accessibility": true])
    let off = DeviceStatus(enabled: false, capabilities: [], permissions: ["screen": true, "accessibility": true])
    let id = "<request id>"
    let ours: [AppFrame] = [
        .hello(platform: .macos, deviceID: "<uuid made on first run>", name: "My Mac", appVersion: "0.1.0", status: on),
        .status(off),
        .result(id: id, .success(.object([:]))),
        .result(id: id, .failure(DeviceError(.stale, "…"))),
        .stopped(chat: "<chat id>"),
    ]
    #expect(try ours.map { try json($0.encoded()) } == examples("App to pebble").map(json))
}

@Test func weReadTheDocumentedFrames() throws {
    let now = ContinuousClock.now
    let request = DeviceRequest(
        id: "<uuid>", session: ChatSession(id: "<chat id>", title: "…"), action: .observe,
        deadline: now + .seconds(30))
    #expect(
        try examples("Pebble to app").map { PebbleFrame($0, now: now) }
            == [.welcome(version: protocolVersion), .request(request), .cancel(id: "<request id>")])
}

@Test func everyActionIsDocumentedAndTheOtherWayRound() throws {
    let sections = document.components(separatedBy: "\n## ").filter { $0.hasPrefix("Actions: ") }
    let rows = sections.joined(separator: "\n").split(separator: "\n").filter { $0.hasPrefix("| `") }
    let names = rows.compactMap { $0.split(separator: "`").dropFirst().first.map(String.init) }
    #expect(Set(names) == Set(Action.allCases.map(\.rawValue)))
    #expect(names.count == Action.allCases.count)
}

@Test func errorAndCloseCodesAreDocumented() throws {
    let errors = try #require(document.components(separatedBy: "\n## Error codes\n").last)
    let all: [ErrorCode] = [
        .off, .stopped, .locked, .permission, .blocked, .denied, .stale, .timeout, .unsupported, .failed,
    ]
    for code in all { #expect(errors.contains("`\(code.rawValue)`")) }
    for code in [CloseCode.replaced, .loginEnded, .disconnected, .tooManyDevices] {
        #expect(document.contains("| `\(code.rawValue)` |"))
    }
}
