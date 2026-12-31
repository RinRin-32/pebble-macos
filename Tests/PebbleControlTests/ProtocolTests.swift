import Foundation
import PebbleProtocol
import Testing

@testable import PebbleControl

/// The computer table of docs/PROTOCOL.md and this code name the same things.
@Test func theDocumentAndTheCodeAgree() throws {
    let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../docs/PROTOCOL.md")
    let text = try String(contentsOf: file, encoding: .utf8)
    let section = try #require(text.components(separatedBy: "## Actions: computer").dropFirst().first)
    var rows: [String: (params: Set<String>, data: Set<String>)] = [:]
    for line in section.prefix(upTo: section.range(of: "\n## ")!.lowerBound).split(separator: "\n") {
        let cells = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard cells.count == 5, let action = names(cells[1]).first else { continue }
        rows[action] = (names(cells[2]), names(cells[3]))
    }
    #expect(Set(rows.keys) == ["list_apps", "check", "open", "observe", "click", "type", "key", "scroll", "end"])

    let samples: [String: JSONValue] = [
        "app": .string("a"), "capture_id": .string("c"), "ref": .string("e1"), "x": .int(1), "y": .int(1),
        "button": .string("left"), "count": .int(1), "text": .string("t"), "keys": .string("tab"),
        "direction": .string("up"), "amount": .int(1), "screenshot": .bool(true),
        "action": .string("open"), "params": .object(["app": .string("a")]), "level": .string("routine"),
        "reason": .string("r"),
    ]
    for (name, row) in rows {
        let action = try #require(Action(rawValue: name))
        var params = samples.filter { row.params.contains($0.key) }
        #expect(params.count == row.params.count, "\(name) has a parameter this test does not know")
        // A click takes one or the other.
        if params["ref"] != nil, params["x"] != nil { params["ref"] = nil }
        #expect(throws: Never.self) { try Command(action, .object(params)) }
    }

    let element = Element(ref: "e1", role: "button", name: "", value: "", x: 0, y: 0, w: 0, h: 0)
    let view = View(window: "", width: 1, height: 1, elements: [element], jpeg: Data([1]))
    guard case .object(let data) = try view.json(captureID: "c", app: "a") else { return #expect(Bool(false)) }
    #expect(Set(data.keys).union(["note"]) == rows["observe"]?.data)
}

/// The names in backticks, without `?`, lists and what is in parentheses.
private func names(_ cell: String) -> Set<String> {
    let parts = cell.replacing(/\(.*?\)/, with: "").split(separator: "`", omittingEmptySubsequences: false)
    let code = parts.enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
    return Set(
        code.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "? ")) }.filter {
            $0.allSatisfy { $0.isLetter || $0 == "_" }
        })
}
