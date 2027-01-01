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

    /// After a key without its end, the next name must stay whole.
    @Test(arguments: [
        ("api_key=abc123", "api_key=***"), ("DB_URL=abc123", "DB_URL=[REDACTED:secret]"),
        ("DATABASE_URL=abc123", "DATABASE_URL=[REDACTED:secret]"), ("TOKEN=abc123", "TOKEN=[REDACTED:secret]"),
    ])
    func theSecretAfterHalfAKey(_ line: String, _ shown: String) {
        let begin = long("-----{B} RSA PRIVATE KEY-----")
        let mark = "[REDACTED:private_key]"
        #expect("\(begin)\n\(line)".hidingCredentials == mark + shown)
        #expect("\(begin)\nDEK-Info: AES-128-CBC,0A\n\nabc+/\r\nab==\n\(line)".hidingCredentials == mark + shown)
        #expect("\(begin)\\nabc\\nde f".hidingCredentials == mark)
    }

    /// Colours inside a name or a key must not keep it from being hidden.
    @Test func colouredOutputIsHiddenToo() {
        let (green, off, erase) = ("\u{1B}[32m", "\u{1B}[0m", "\u{1B}[K")
        let cases = [
            ("\(green)\"token\"\(off)\u{1B}[1;39m:\(off) \(green)\"abc\"\(off)", #""token": "***""#),
            ("\(green)password\(off)=abc", "password=***"),
            ("\(green)MY_TOKEN\(off)=abc", "MY_TOKEN=[REDACTED:secret]"),
            ("\u{1B}[01;31m\(erase)ghp_\u{1B}[m\(erase)" + long("{a36}"), "[REDACTED:api_key]"),
            ("\u{1B}]0;title\u{07}\u{1B}(Bplain\u{1B}", "plain⟨1B⟩"),
        ]
        for (text, shown) in cases {
            let step = Chat.Step(call: "", tool: "", title: text, state: .done, output: text)
            #expect(step.shownOutput == shown && step.shownTitle == shown)
        }
    }

    /// While a command runs only the end is kept, and it begins with a whole word.
    @Test func theCutIsNotInsideASecret() {
        var chat = Chat()
        let chunk = "TOKEN=" + String(repeating: "s", count: 100) + " " + String(repeating: "x", count: 19_950)
        let run = #"{"type":"tool_info","items":[{"call_id":"a","func_name":"bash"}]}"#
        for json in [run, #"{"type":"tool_output_chunk","call_id":"a","chunk":"\#(chunk)"}"#] {
            _ = chat.take(ServerEvent(id: nil, name: "", data: Data(json.utf8)))
        }
        guard case .step(let step)? = chat.entries.first?.content else {
            Issue.record("no step")
            return
        }
        #expect(!step.shownOutput.contains("s") && step.shownOutput.count == 19_950)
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
        arguments: [
            "https://a:", "\"token\": \"", "_", "A_", "-----{B} PRIVATE KEY-----", "key=",
            "-----{B} PRIVATE KEY-----\nA A\n", "\u{1B}]",
        ])
    func aLongLineIsQuick(_ piece: String) {
        let text = String(repeating: long(piece), count: 200_000 / long(piece).count)
        let time = ContinuousClock().measure { _ = text.asOutput }
        #expect(time < .seconds(5))
    }
}
