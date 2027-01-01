import Foundation
import Testing

@testable import PebbleKit

@Suite struct BlocksTests {
    /// Short, to compare. `*a*`, `**b**`, `` `c` ``, `~d~`, and `<address>` behind a link.
    private func plain(_ text: AttributedString) -> String {
        text.runs.map { run in
            let style = run.inlinePresentationIntent ?? []
            var words = String(text[run.range].characters)
            if style.contains(.code) { words = "`\(words)`" }
            if style.contains(.emphasized) { words = "*\(words)*" }
            if style.contains(.stronglyEmphasized) { words = "**\(words)**" }
            if style.contains(.strikethrough) { words = "~\(words)~" }
            return words + (run.link.map { "<\($0)>" } ?? "")
        }.joined()
    }
    private func plain(_ block: Block) -> String {
        switch block {
        case .text(let text): return plain(text)
        case .heading(let level, let text): return "h\(level) " + plain(text)
        case .code(let language, let code): return "code \(language): \(code)"
        case .formula(let tex): return "formula: \(tex)"
        case .picture(let url, let title): return "picture \(title)<\(url)>"
        case .quote(let callout, let inside): return "quote \(callout?.rawValue ?? "")\(inside.map(plain))"
        case .list(let list):
            let items = list.items.map { item in
                (item.isDone.map { $0 ? "[x] " : "[ ] " } ?? "") + item.blocks.map(plain).joined(separator: " | ")
            }
            return "list \(list.start.map(String.init) ?? "-") \(items)"
        case .table(let table):
            return "table \(table.alignments) \(([table.head] + table.rows).map { $0.map(plain) })"
        case .line: return "line"
        }
    }
    private func read(_ text: String) -> [String] { Blocks(text).all.map(plain) }

    @Test(arguments: [
        ("Tea **and** *milk* `now` ~~no~~", ["Tea **and** *milk* `now` ~no~"]),
        ("one\ntwo\n\nthree", ["one\ntwo", "three"]),
        ("# Tea\n## Milk", ["h1 Tea", "h2 Milk"]),
        ("```Swift title\nlet a = \"*b*\"\n\nlet c\n```", ["code swift: let a = \"*b*\"\n\nlet c"]),
        ("```\n\n```", ["code : "]),
        ("- a\n  - b\n- c", [#"list - ["a | list - [\"b\"]", "c"]"#]),
        ("3. a\n4. b", [#"list 3 ["a", "b"]"#]),
        ("- [x] a\n- [ ] b", [#"list - ["[x] a", "[ ] b"]"#]),
        ("> a\n> b", [#"quote ["a\nb"]"#]),
        ("> [!WARNING]\n> Hot", [#"quote warning["Hot"]"#]),
        ("> [!OTHER]\n> Hot", [#"quote ["[!OTHER]\nHot"]"#]),
        ("a\n\n---\n\nb", ["a", "line", "b"]),
        ("snake_case_name and __init__ and __all of it__", ["snake_case_name and __init__ and **all of it**"]),
        ("a\r\nb\r\n\r\nc", ["a\nb", "c"]),
        ("a<br>b <kbd>K</kbd> <b onclick=x>", ["a\nb K <b onclick=x>"]),
        ("<details>\n<summary>More</summary>\n\n*b*\n\n</details>", ["More", "*b*"]),
        ("<script>x</script>", ["<script>x</script>"]),
        ("[[lang:ja]]Tea[[lang:en-GB]] [[la", ["Tea"]),
        ("", []),
    ]) func whatAnAnswerCanHave(_ text: String, _ blocks: [String]) { #expect(read(text) == blocks) }

    @Test func tables() {
        let text = "| a | b | c |\n|---|:-:|--:|\n| 1 | **2** |\n| 1 | 2 | 3 | 4 |"
        #expect(
            read(text) == [
                #"table [PebbleKit.Block.Table.Alignment.leading, PebbleKit.Block.Table.Alignment.center, "#
                    + #"PebbleKit.Block.Table.Alignment.trailing] "#
                    + #"[["a", "b", "c"], ["1", "**2**", ""], ["1", "2", "3"]]"#
            ])
    }

    /// Only the web opens with a click. What is not a link says where it goes.
    @Test(arguments: [
        ("[a](https://x.test/b)", ["a<https://x.test/b>"]),
        ("[a](file:///etc/hosts)", ["a (file:///etc/hosts)"]),
        ("[a](pebble://approve)", ["a (pebble://approve)"]),
        ("[a](javascript:alert)", ["a (javascript:alert)"]),
        ("[a](/admin)", ["a (/admin)"]),
        ("[a](https:)", ["a (https:)"]),
        ("<https://x.test>", ["https://x.test<https://x.test>"]),
        ("one ![cup](https://x.test/c.png) two", ["one", "picture cup<https://x.test/c.png>", "two"]),
        ("![cup](file:///c.png)", ["cup"]),
        ("# ![cup](https://x.test/c.png)", ["h1 cup"]),
    ]) func links(_ text: String, _ blocks: [String]) { #expect(read(text) == blocks) }

    @Test(arguments: [
        (#"so \(a_1 * b_2 * c\) is"#, ["so `a_1 * b_2 * c` is"]),
        ("so\n$$\na\n\n= *b*\n$$\nis", ["so", "formula: a\n\n= *b*", "is"]),
        (#"\[x\] and \[y\]"#, ["formula: x", "and", "formula: y"]),
        ("It costs $5 and $6.", ["It costs $5 and $6."]),
        (#"`\(a\)` and ``$$ ` $$``"#, [#"`\(a\)` and `$$ ` $$`"#]),
        ("```\n$$\na\n$$\n```", ["code : $$\na\n$$"]),
        ("`$$`<br>`$$`", ["`$$`\n`$$`"]),
        ("~~~\n$$\n~~~\n$$", ["code : $$", "$$"]),
        ("> ~~~\n> $$a$$\n> ~~~", [#"quote ["code : $$a$$"]"#]),
        ("# So \\(x\\) $$y$$", ["h1 So `x` `y`"]),
        (#"\\(a\\)"#, [#"\(a\)"#]),
        ("$$ no end", ["$$ no end"]),
        ("$$$$", ["$$$$"]),
        ("\(Formulas.first)0\(Formulas.last) \\(a\\)", ["0 `a`"]),
        ("    code \\(a\\)", ["code : code \\(a\\)"]),
        ("[a](https://x.test/\\(b\\))", ["a<https://x.test/%5C(b%5C)>"]),
    ]) func formulas(_ text: String, _ blocks: [String]) { #expect(read(text) == blocks) }

    /// Apple's reader alone ends the app here. The small stack is the one of a
    /// thread in the background.
    /// The text of a link must not say that it goes somewhere else.
    @Test(arguments: [
        ("[https://bank.test](https://evil.test/x)", "https://bank.test<https://evil.test/x> (evil.test)"),
        ("[bank.test/login](https://evil.test)", "bank.test/login<https://evil.test> (evil.test)"),
        (
            "[Log in at **Bank.test**](https://evil.test)",
            "Log in at <https://evil.test>**Bank.test**<https://evil.test> (evil.test)"
        ),
        ("[`bank.test`](https://evil.test)", "`bank.test`<https://evil.test> (evil.test)"),
        ("[bank\u{200B}.test](https://evil.test)", "bank\u{200B}.test<https://evil.test> (evil.test)"),
        ("[see 192.0.2.1 now](https://evil.test)", "see 192.0.2.1 now<https://evil.test> (evil.test)"),
        ("[a..bank.test.](https://evil.test)", "a..bank.test.<https://evil.test> (evil.test)"),
        ("[version 1.2.3, e.g. this](https://evil.test)", "version 1.2.3, e.g. this<https://evil.test>"),
        ("[bank。test](https://evil.test)", "bank。test<https://evil.test> (evil.test)"),
        ("[evil.test.bank.test](https://evil.test)", "evil.test.bank.test<https://evil.test> (evil.test)"),
        ("[https://localhost](https://evil.test)", "https://localhost<https://evil.test> (evil.test)"),
        ("[192.0.2.1](https://evil.test)", "192.0.2.1<https://evil.test> (evil.test)"),
        ("[Bank](https://bank.test@evil.test/)", "Bank<https://bank.test@evil.test/> (evil.test)"),
        ("<https://bank.test@evil.test/>", "https://bank.test@evil.test/<https://bank.test@evil.test/> (evil.test)"),
        // Nothing to say here.
        ("[Bank](https://evil.test)", "Bank<https://evil.test>"),
        (
            "<https://tea.test:8080/a/b.html?c=d.e>",
            "https://tea.test:8080/a/b.html?c=d.e<https://tea.test:8080/a/b.html?c=d.e>"
        ),
        ("[WWW.Tea.test, 1.5 litres](https://tea.test/x)", "WWW.Tea.test, 1.5 litres<https://tea.test/x>"),
        ("[a](file:///\u{202E}x)", "a (file:///⟨202E⟩x)"),
    ]) func aLinkShowsWhereItGoes(_ text: String, _ shown: String) { #expect(read(text) == [shown]) }

    /// Each took minutes when every beginning searched its end anew.
    @Test(arguments: ["\\(", "\\[", "\\( a ", "$$\n\\[ a\n", "\\(a\\) ", "$$ \\[ \\( `a\n"])
    func manyBeginningsTakeNoTime(_ part: String) {
        let text = String(repeating: part, count: 60_000 / part.utf8.count)
        let time = ContinuousClock().measure { _ = Formulas(text) }
        #expect(time < .seconds(5))
    }

    /// The text of a link, where an address is searched in, and what else has an end
    /// to be looked for.
    @Test(arguments: ["a", "a-", "a.", "a。", "1", "1.", ":1", "a/", "\(String(repeating: "a", count: 250)) "])
    func longLinksTakeNoTime(_ part: String) {
        let text = "[" + String(repeating: part, count: 60_000 / part.utf8.count) + "](https://x.test)"
        let time = ContinuousClock().measure { _ = Blocks(text) }
        #expect(time < .seconds(5))
    }

    @Test func manyKindsOfCodeMarksTakeNoTime() {
        let text = (1..<340).map { String(repeating: "`", count: $0) + "a" }.joined()
        let time = ContinuousClock().measure { _ = Blocks(text) }
        #expect(time < .seconds(5))
    }

    @Test func anEndIsSearchedAgainInTheNextLine() {
        #expect(read("\\(a\n\\(b\\)") == ["(a\n`b`"])
        #expect(read("\\(a `\n` \\(b\\)") == ["(a ` ` `b`"])
    }

    @Test(arguments: [">", "- ", "*a **b ", "![", "~~a *b "]) func deepTextDoesNoHarm(_ part: String) async {
        for count in [59, 400, 20000] {
            let text =
                String(repeating: part, count: count) + "a"
                + String(repeating: ["*a **b ": "c** d*", "![": "](b)", "~~a *b ": "c* d~~"][part] ?? "", count: count)
            await withCheckedContinuation { (go: CheckedContinuation<Void, Never>) in
                let thread = Thread {
                    #expect(!Blocks(text).all.isEmpty)
                    go.resume()
                }
                thread.stackSize = 512 << 10
                thread.start()
            }
        }
    }

    @Test func tooDeepIsShownAsItIs() {
        let text = String(repeating: ">", count: 100) + " **a**"
        #expect(read(text) == [text])
    }

    /// What is finished stays the same, and the pieces make the same as the whole.
    @Test(arguments: 0..<12) func inPieces(_ seed: UInt64) {
        var random = Numbers(state: seed)
        let parts = [
            "Tea **and** milk", "a `b` \\(x\\) c", "- a\n- b", "  - c", "1. one", "2. two", "```swift\nlet a\n\nb\n```",
            "$$\na\n\nb\n$$", "so \\[x\n= y\\] is", "> so", "> - a\n> - b", "| a | b |\n|---|---|\n| 1 | 2 |", "# H",
            "---", "===", "    x", "é👩‍👩‍👧*", "<details>", "2", "-", "[a](https://x.test)", "$$",
        ]
        let text = (0..<30).map { _ in
            parts.randomElement(using: &random)! + ["\n", "\n\n", "\n\n\n", "\r\n\r\n"].randomElement(using: &random)!
        }.joined()
        var (running, sofar, before) = (Blocks(isFinished: false), "", [Block]())
        for piece in text.unicodeScalars {
            sofar.unicodeScalars.append(piece)
            running.update(sofar, isFinished: false)
            before = running.all
            let whole = Blocks(sofar).all
            guard before == whole else {
                Issue.record("\(before.map(plain)) is not \(whole.map(plain)): \(sofar.debugDescription)")
                return
            }
        }
        running.update(sofar, isFinished: true)
        #expect(running.all == before)
    }

    /// A long answer does not get slower with each word.
    @Test func finishedBlocksAreNotReadAgain() {
        let text = (0..<500).map { "Part \($0) of **the** answer.\n\n" }.joined()
        var running = Blocks(text + "a", isFinished: false)
        #expect(running.unfinished == 2)
        running.update(text + "a b\n\nc\n", isFinished: false)
        #expect(running.unfinished == 1 && running.all.count == 502)
    }

    /// Where a link goes can come last.
    @Test func atTheEndEverythingIsReadOnceMore() {
        let text = "[a][1] is\n\nb\n\n[1]: https://x.test\n"
        var running = Blocks()
        for end in text.indices { running.update(String(text[...end]), isFinished: false) }
        #expect(running.all.map(plain) == ["[a][1] is", "b"])
        running.update(text, isFinished: true)
        #expect(running.all.map(plain) == ["a<https://x.test> is", "b"])
    }

    @Test func anotherTextBeginsAnew() {
        var blocks = Blocks("one\n\ntwo\n\nthree", isFinished: false)
        blocks.update("four\n\nfive", isFinished: false)
        #expect(blocks.all.map(plain) == ["four", "five"])
    }
}

/// The same random numbers each time.
private struct Numbers: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
