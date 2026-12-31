import Foundation
import PebbleProtocol
import Testing

@testable import PebbleKit

/// `{a20}` is twenty times "a", `{B}` and `{E}` are BEGIN and END: this repo must
/// not hold anything that looks like a real key.
private func long(_ text: String) -> String {
    text.replacing("{B}", with: "BEGIN").replacing("{E}", with: "END")
        .replacing(/\{([a-zA-Z])(\d+)\}/) { String(repeating: String($0.output.1), count: Int($0.output.2)!) }
}

struct CredentialTests {
    /// What pebble's own code for the web page makes of the same lines.
    @Test func hidesWhatTheWebPageHides() throws {
        let cases = try Recording("credentials").lines
        #expect(cases.count > 15)
        for one in cases {
            let (text, shown) = (try #require(one["text"]?.string), try #require(one["shown"]?.string))
            #expect(long(text).hidingCredentials == long(shown))
        }
    }

    /// While a command still runs, only a part of a key may be there.
    @Test func aPartOfAKeyIsHiddenToo() {
        let begin = long("-----{B} PRIVATE KEY-----")
        let end = long("-----{E} PRIVATE KEY-----")
        #expect("a \(begin)\nabc+/=\nde".hidingCredentials == "a [REDACTED:private_key]")
        #expect("abc\nde\n\(end)\nnext".hidingCredentials == "[REDACTED:private_key]\nnext")
        #expect("look for \(begin)\". Then go on".hidingCredentials == "look for [REDACTED:private_key]\". Then go on")
    }

    @Test func aTokenInTwoPieces() {
        var chat = Chat()
        let start = #"{"type":"tool_info","items":[{"call_id":"a","func_name":"bash","header":"TOKEN=abc"}]}"#
        for json in [start]
            + ["MY_TO", "KEN=ab", "cd ok"].map({ #"{"type":"tool_output_chunk","call_id":"a","chunk":"\#($0)"}"# })
        {
            _ = chat.take(ServerEvent(id: nil, name: "", data: Data(json.utf8)))
        }
        guard case .step(let step)? = chat.entries.first?.content else {
            Issue.record("no step")
            return
        }
        #expect(step.shownOutput == "MY_TOKEN=[REDACTED:secret] ok" && step.shownTitle == "TOKEN=[REDACTED:secret]")
    }

    /// A mark could stand for a command.
    @Test func aCardHidesNothing() throws {
        let text = "MY_TOKEN=$(rm${IFS}x) ls"
        let item: JSONValue = .object(["header": .string(text)])
        #expect(Card(.object(["items": .array([item])])).items.first?.text == text)
    }

    /// A long line must not hold up the window.
    @Test(
        .timeLimit(.minutes(1)),
        arguments: ["https://a:", "\"token\": \"", "_", "A_", "-----{B} PRIVATE KEY-----", "key="])
    func aLongLineIsQuick(_ piece: String) {
        let text = String(repeating: long(piece), count: 200_000 / long(piece).count)
        let time = ContinuousClock().measure { _ = text.hidingCredentials }
        #expect(time < .seconds(5))
    }
}
