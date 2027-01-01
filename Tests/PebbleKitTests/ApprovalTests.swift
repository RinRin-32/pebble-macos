import Foundation
import PebbleProtocol
import Testing
import os

@testable import PebbleKit

private let click = Press(source: .person)

private func item(_ more: String = "", call: String = "a", header: String = "⚙ bash: ls") -> String {
    #"{"call_id":"\#(call)","func_name":"bash","header":"\#(header)","preview":"","approval_label":"bash","needs_approval":true\#(more)}"#
}
private func request(_ items: String..., id: String = "c") -> String {
    #"{"type":"approve_request","cycle_id":"\#(id)","items":[\#(items.joined(separator: ","))]}"#
}
private func card(_ json: String) -> Card { Card(JSONValue(Data(json.utf8))!) }

/// On the screen since 0, and all of it was seen.
private func open(_ json: String) -> OpenCard {
    var open = OpenCard(card(json))
    open.shownAt = 0
    open.shown = Set(open.card.items.indices)
    return open
}

struct ApprovalRuleTests {
    @Test func anOrdinaryCard() {
        let card = open(request(item()))
        for decision in [Decision.once, .always, .no] {
            #expect(card.obstacle(to: decision, by: "sam", click, at: 1) == nil)
        }
        #expect(card.alwaysLabels == ["bash"])
    }

    /// Rule 5.
    @Test func nothingCountsBeforeItCanBeRead() {
        var card = open(request(item()))
        for decision in [Decision.once, .always, .no] {
            #expect(card.obstacle(to: decision, by: "sam", click, at: 0.59) == .tooEarly)
            #expect(card.obstacle(to: decision, by: "sam", click, at: 0.6) == nil)
            #expect(card.obstacle(to: decision, by: "sam", Press(source: .person, isHeld: true), at: 9) == .heldKey)
        }
        card.shownAt = nil
        #expect(card.obstacle(to: .once, by: "sam", click, at: 9) == .tooEarly)
    }

    /// Rule 2. VoiceOver must work, and a no does no harm.
    @Test func softwareCannotApprove() {
        let card = open(request(item()))
        let software = Press(source: .software)
        #expect(card.obstacle(to: .once, by: "sam", software, at: 1) == .notAPerson)
        #expect(card.obstacle(to: .always, by: "sam", software, at: 1) == .notAPerson)
        #expect(card.obstacle(to: .no, by: "sam", software, at: 1) == nil)
        #expect(card.obstacle(to: .once, by: "sam", Press(source: .assistant), at: 1) == nil)
    }

    /// Rule 6.
    @Test func allOfTheTextMustHaveBeenShown() {
        var card = open(request(item(), item(call: "b")))
        card.shown = [1]
        #expect(card.obstacle(to: .once, by: "sam") == .notAllShown)
        #expect(card.obstacle(to: .always, by: "sam") == .notAllShown)
        #expect(card.obstacle(to: .no, by: "sam") == nil)
    }

    /// Rule 7. Whatever is new or missing: a no is possible, a yes is not.
    @Test(arguments: [
        request(item(#","new_field":1"#)), request(item(#","every_time":"yes""#)), request(item(#","approver":7"#)),
        request(item(call: "")), request(item(header: "")), request(), request(item(), #""text""#),
        request(item(#","error":"broken""#)),
    ])
    func whatIsNotKnownCanOnlyBeRefused(_ json: String) {
        let card = open(json)
        #expect(card.obstacle(to: .once, by: "sam") == .unknownKind)
        #expect(card.obstacle(to: .always, by: "sam") == .unknownKind)
        #expect(card.obstacle(to: .no, by: "sam") == nil)
    }

    /// Pebble would take an answer without a name for its oldest card.
    @Test func alwaysIsOnlyForWhatIsWhole() {
        func labels(_ tool: String, _ more: String = "") -> [String] {
            let json =
                #"{"call_id":"a","func_name":"\#(tool)","header":"h","approval_label":"x","needs_approval":true\#(more)}"#
            let card = open(request(json))
            #expect(card.obstacle(to: .once, by: "sam") == nil)
            #expect(card.obstacle(to: .always, by: "sam") == (card.alwaysLabels.isEmpty ? .noAlways : nil))
            #expect(card.card.items[0].isComplete == !card.alwaysLabels.isEmpty)
            return card.alwaysLabels
        }
        for tool in ["bash", "write_file", "edit_file"] { #expect(labels(tool) == ["x"]) }
        for tool in ["mcp__shell__run", "web_fetch", "browser"] {
            #expect(labels(tool) == [])
            // Pebble does not say with it that nothing is missing.
            #expect(labels(tool, #","exact":true"#) == [])
            #expect(labels(tool, #","exact":true,"complete":true"#) == ["x"])
        }
        // The call is all there, and what it starts does more.
        for tool in [
            "task_agent", "dispatch_agent", "skills", "use_prompt", "spawn_workstream", "spawn_batch",
            "send_to_workstream", "watch", "setup_env", "publish_work",
        ] {
            #expect(labels(tool) == [] && labels(tool, #","complete":true"#) == [])
        }
        #expect(labels("bash", #","complete":false"#) == [])
        // One of them is enough.
        let two = open(
            request(item(), #"{"call_id":"b","func_name":"web_fetch","header":"h","needs_approval":true}"#))
        #expect(two.alwaysLabels == [])
    }

    /// The words of the card: shortened, or only the beginning of more.
    @Test(arguments: [("task_agent", "", false), ("task_agent", #","complete":true"#, true), ("bash", "", true)])
    func whetherTheTextIsWhole(_ tool: String, _ more: String, _ isWhole: Bool) {
        let json = #"{"call_id":"a","func_name":"\#(tool)","header":"h","needs_approval":true\#(more)}"#
        #expect(card(request(json)).items[0].hasWholeText == isWhole)
    }

    /// A new field on the card itself could change what a yes means, too.
    @Test func aNewFieldOnTheCardCanOnlyBeRefused() {
        let known = request(item()).dropLast() + #","judge_pending":true,"parent_call_id":"p","ws_id":"w"}"#
        #expect(open(String(known)).obstacle(to: .once, by: "sam") == nil)
        let new = open(request(item()).dropLast() + #","for_all":true}"#)
        #expect(new.obstacle(to: .once, by: "sam") == .unknownKind && new.obstacle(to: .no, by: "sam") == nil)
    }

    @Test func aCardWithoutANameCannotBeAnswered() {
        #expect(open(request(item(), id: "")).obstacle(to: .no, by: "sam") == .unknownKind)
    }

    @Test func someCardsAreForOnePerson() {
        let card = open(request(item(#","approver":"sam""#)))
        #expect(card.obstacle(to: .once, by: "sam") == nil)
        #expect(card.obstacle(to: .once, by: "kim") == .notYours)
        #expect(card.obstacle(to: .once, by: nil) == .notYours)
        #expect(card.obstacle(to: .no, by: "kim") == nil)
    }

    @Test func alwaysSaysForWhat() {
        let every = open(request(item(#","every_time":true"#)))
        #expect(every.alwaysLabels.isEmpty && every.obstacle(to: .always, by: "sam") == .noAlways)
        #expect(every.obstacle(to: .once, by: "sam") == nil)
        let two = request(item(), item(call: "b"), item(#","every_time":true"#, call: "c"))
        #expect(open(two).alwaysLabels == ["bash"])
        let budget = item().replacing(#""approval_label":"bash""#, with: #""approval_label":"__budget_override__""#)
        #expect(open(request(budget)).alwaysLabels.isEmpty)
    }

    /// The opinion of the judge may come later. Another text is another question.
    @Test func whatWasReadCountsOnlyForThatText() {
        var card = open(request(item()))
        card.update(PebbleKitTests.card(request(item(#","judge_verdict":{"risk_level":"low"}"#))))
        #expect(card.obstacle(to: .once, by: "sam", click, at: 1) == nil && card.card.items[0].verdict?.risk == "low")
        card.update(PebbleKitTests.card(request(item(header: "⚙ bash: rm -r ."))))
        #expect(card.shown.isEmpty && card.shownAt == nil)
    }

    /// Pebble sends it only when it is above the risk of the rule that is shown.
    @Test(arguments: [
        (#""critical""#, "critical"), (#""low""#, "medium"), (#""""#, "medium"), (#""new""#, "medium"), ("7", "medium"),
    ]) func theHigherRiskIsShownAndLocksNothing(_ highest: String, _ shown: String) {
        let verdict = #","heuristic_verdict":{"risk_level":"medium","highest_risk":\#(highest)}"#
        let card = open(request(item(verdict)))
        #expect(card.card.items[0].verdict?.risk == shown)
        #expect(card.obstacle(to: .once, by: "sam", click, at: 1) == nil && card.alwaysLabels == ["bash"])
    }

    /// Also when it comes later. A second opinion counts, but not below the rules.
    @Test func theJudgeDoesNotHideTheRiskOfTheRules() {
        let rules = #","heuristic_verdict":{"risk_level":"medium","highest_risk":"high"}"#
        var card = open(request(item(rules)))
        for (judge, shown) in [("critical", "critical"), ("low", "high"), ("new", "high")] {
            let verdict = JSONValue.object(["risk_level": .string(judge), "recommendation": .string("approve")])
            card.card.judge("a", verdict)
            #expect(card.card.items[0].verdict?.risk == shown && card.card.items[0].verdict?.advice == "approve")
        }
        #expect(
            PebbleKitTests.card(request(item(rules + #","judge_verdict":{"risk_level":"low"}"#))).items[0].verdict?.risk
                == "high")
        // What was read still counts.
        card.update(PebbleKitTests.card(request(item())))
        #expect(card.obstacle(to: .once, by: "sam", click, at: 1) == nil)
    }

    @Test func nothingIsHiddenInTheText() {
        #expect("a\u{202E}b\u{200B}c\rd\u{A0}e".showingHidden == "a⟨202E⟩b⟨200B⟩c⟨D⟩d⟨A0⟩e")
        #expect("\u{1B}[2mls\u{1B}[0m\n\tü é 你 👍🏽 ❤️".showingHidden == "ls\n\tü é 你 👍🏽 ❤️")
        #expect("\u{1B}[2Jx".showingHidden == "⟨1B⟩[2Jx")
        #expect("x\u{E0041}\u{3164}".showingHidden == "x⟨E0041⟩⟨3164⟩")
        let item = card(request(item(header: "ls\u{200B}"))).items[0]
        #expect(item.text == "ls⟨200B⟩")
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct ApprovalTests {
    final class Clock { var now: TimeInterval = 0 }
    let clock = Clock()

    /// A chat with these cards open, on the screen since 0 and read.
    private func chat(_ requests: [String], reply: @escaping FakeStreams.Reply) async -> (LiveChat, FakeStreams) {
        let web = FakeStreams(
            [.init(lines: requests.map { .text("data: \($0)\n\n") })],
            reply: {
                ["approve", "approval-mode"].contains($0.url!.lastPathComponent)
                    ? try await reply($0) : (200, #"{"messages":[]}"#)
            })
        let client = PebbleClient(
            address: home, store: MemoryLogins(login("old")), transport: web, now: { start }, sleep: { _ in })
        let chat = LiveChat(client: client, node: "n", id: "c1", time: { [clock] in clock.now })
        await chat.run()
        for card in chat.cards {
            chat.appeared(card.id)
            for (place, item) in card.card.items.enumerated() { chat.showedAll(item.text, of: place, in: card.id) }
        }
        clock.now = 1
        return (chat, web)
    }
    private func approvals(_ web: FakeStreams) async -> [JSONValue] {
        await web.told.filter { $0.hasPrefix("POST approve ") }
            .compactMap { JSONValue(Data($0.dropFirst("POST approve ".count).utf8)) }
    }

    /// Rule 4: with two cards open, the answer is for the one that was pressed.
    @Test func theAnswerNamesItsCard() async throws {
        let (chat, web) = await chat([request(item(), id: "one"), request(item(call: "b"), id: "two")]) { _ in
            (200, #"{"status":"ok","cycle_id":"two"}"#)
        }
        try await chat.answer("two", .always, note: "fine", press: click)
        #expect(
            await approvals(web) == [
                .object([
                    "approved": .bool(true), "always": .bool(true), "feedback": .string("fine"),
                    "cycle_id": .string("two"),
                ])
            ])
        #expect(chat.cards.map(\.phase) == [.open, .answered])
        await #expect(throws: Obstacle.answered) { try await chat.answer("two", .no, press: click) }
        await #expect(throws: Obstacle.gone) { try await chat.answer("three", .once, press: click) }
        #expect(await approvals(web).count == 1)
    }

    @Test func aNoIsSentAsANo() async throws {
        let (chat, web) = await chat([request(item())]) { _ in (200, #"{"status":"ok","cycle_id":"c"}"#) }
        try await chat.answer("c", .no, press: click)
        let sent = await approvals(web)
        #expect(sent.first?["approved"] == .bool(false) && sent.first?["always"] == .bool(false))
    }

    /// Rule 8: only pebble's word counts.
    @Test(arguments: [
        (200, #"{"status":"ok","cycle_id":null}"#, Obstacle.gone), (200, #"{"status":"ok","cycle_id":"x"}"#, .gone),
        (200, "nonsense", .gone), (409, #"{"error":"stale cycle_id"}"#, .gone), (403, "{}", .notYours),
    ])
    func withoutPebblesYesItIsNotApproved(_ status: Int, _ body: String, _ obstacle: Obstacle) async {
        let (chat, _) = await chat([request(item())]) { _ in (status, body) }
        await #expect(throws: obstacle) { try await chat.answer("c", .once, press: click) }
        #expect(chat.cards.map(\.phase) == [.open])
    }

    @Test func aLostAnswerLeavesTheCardOpen() async {
        let (chat, _) = await chat([request(item())]) {
            _ in throw URLError(.timedOut)
        }
        await #expect(throws: PebbleError.unreachable(.timedOut)) { try await chat.answer("c", .once, press: click) }
        #expect(chat.cards.map(\.phase) == [.open])
    }

    @Test func whatMayNotBeIsNotSent() async {
        let (chat, web) = await chat([request(item())]) { _ in (200, #"{"status":"ok","cycle_id":"c"}"#) }
        await #expect(throws: Obstacle.notAPerson) {
            try await chat.answer("c", .once, press: Press(source: .software))
        }
        // It moved to another place on the screen.
        chat.appeared("c")
        await #expect(throws: Obstacle.tooEarly) { try await chat.answer("c", .once, press: click) }
        #expect(await approvals(web).isEmpty)
    }

    /// Two clicks, or the click and a key: the second finds the card taken.
    @Test func aCardIsAnsweredOnce() async throws {
        let gate = Gate()
        let (chat, web) = await chat([request(item())]) {
            _ in
            await gate.wait()
            return (200, #"{"status":"ok","cycle_id":"c"}"#)
        }
        let first = Task { try await chat.answer("c", .once, press: click) }
        await gate.isReached()
        #expect(chat.cards.first?.isSending == true)
        await #expect(throws: Obstacle.answered) { try await chat.answer("c", .always, press: click) }
        gate.open()
        try await first.value
        #expect(await approvals(web).count == 1)
    }

    /// The same card with another text: read again, and wait again.
    @Test func aChangedCardStartsAgain() async {
        let (chat, _) = await chat([request(item()), request(item(header: "⚙ bash: rm"))]) { _ in (200, "{}") }
        #expect(chat.cards.count == 1 && chat.cards[0].card.items[0].title == "⚙ bash: rm")
        chat.showedAll("⚙ bash: ls", of: 0, in: "c")
        chat.showedAll("⚙ bash: rm", of: 5, in: "c")
        #expect(chat.cards[0].shown == [0])
    }

    /// It changed under the finger: the time to read starts again, by itself.
    @Test func aCardThatChangesOnTheScreenWaitsAgain() async {
        let gate = Gate()
        let changed = request(item(header: "⚙ bash: rm"))
        let web = FakeStreams(
            [
                .init(lines: [
                    .text("data: \(request(item()))\n\n"), .wait { await gate.wait() }, .text("data: \(changed)\n\n"),
                ])
            ], reply: { _ in (200, #"{"messages":[]}"#) })
        let client = PebbleClient(
            address: home, store: MemoryLogins(login("old")), transport: web, now: { start }, sleep: { _ in })
        let chat = LiveChat(client: client, node: "n", id: "c1", time: { [clock] in clock.now })
        let running = Task { await chat.run() }
        while chat.cards.isEmpty { await Task.yield() }
        chat.appeared("c")
        clock.now = 5
        gate.open()
        await running.value
        #expect(chat.cards[0].shownAt == 5)
    }

    /// After a loss the same card comes again. What was read counts, because the
    /// view stays and does not tell it once more.
    @Test func afterALossTheCardCanBeAnswered() async throws {
        let connected = #"{"type":"connected"}"#
        let (first, second) = (Gate(), Gate())
        func lines(_ gate: Gate) -> [FakeStreams.Line] {
            [.text("id: 3\ndata: \(connected)\n\ndata: \(request(item()))\n\n"), .wait { await gate.wait() }]
        }
        let web = FakeStreams(
            [.init(lines: lines(first)), .init(lines: lines(second))],
            reply: {
                $0.url!.lastPathComponent == "approve"
                    ? (200, #"{"status":"ok","cycle_id":"c"}"#) : (200, #"{"messages":[]}"#)
            })
        let client = PebbleClient(
            address: home, store: MemoryLogins(login("old")), transport: web, now: { start }, sleep: { _ in })
        let chat = LiveChat(client: client, node: "n", id: "c1", time: { [clock] in clock.now })
        let running = Task { await chat.run() }
        while chat.cards.isEmpty { await Task.yield() }
        chat.appeared("c")
        chat.showedAll("⚙ bash: ls", of: 0, in: "c")
        let before = chat.cards
        clock.now = 5
        first.open()
        await second.isReached()
        while chat.connection != .connected { await Task.yield() }
        #expect(chat.cards == before && chat.cards[0].shownAt == 0)
        try await chat.answer("c", .once, press: click)
        second.open()
        await running.value
        #expect(await approvals(web).count == 1)
    }

    @Test func theTextOfAnotherCardDoesNotCount() async {
        let web = FakeStreams(
            [.init(lines: [.text("data: \(request(item()))\n\n")])],
            reply: { _ in (200, #"{"messages":[]}"#) })
        let client = PebbleClient(
            address: home, store: MemoryLogins(login("old")), transport: web, now: { start }, sleep: { _ in })
        let chat = LiveChat(client: client, node: "n", id: "c1")
        await chat.run()
        chat.showedAll("⚙ bash: rm", of: 0, in: "c")
        chat.showedAll("⚙ bash: ls", of: 1, in: "c")
        #expect(chat.cards[0].shown.isEmpty)
        chat.showedAll("⚙ bash: ls", of: 0, in: "c")
        #expect(chat.cards[0].shown == [0])
    }

    /// The other way to pebble must not lead around the rules.
    @Test func approvalsGoOnlyThroughACard() async {
        let web = FakeStreams([], answer: "{}")
        let client = PebbleClient(
            address: home, store: MemoryLogins(login("old")), transport: web, now: { start }, sleep: { _ in })
        for last in ["approve", "Approve", "approval-mode", "approval-default", "full-access", "trust"] {
            await #expect(throws: PebbleError.self) { try await client.data(["v1", last], method: "POST") }
        }
        for path in [["v1", "w/approve"], ["v1", "approve/"]] {
            await #expect(throws: PebbleError.self) { try await client.data(path, method: "POST") }
        }
        await #expect(throws: PebbleError.self) {
            try await client.data(["v1", "new"], method: "POST", json: ["auto_approve": true])
        }
        #expect(await web.told.isEmpty)
    }

    /// Who is signed in takes a moment to find out. The moment of the press and
    /// the card that was pressed count, not what came meanwhile.
    @Test(arguments: [false, true]) func whatCountsIsThePress(_ changes: Bool) async throws {
        let (asked, next) = (Gate(), Gate())
        let web = FakeStreams(
            [
                .init(lines: [
                    .text("data: \(request(item()))\n\n"), .wait { await next.wait() },
                    .text("data: \(request(item(header: changes ? "⚙ bash: rm" : "⚙ bash: ls")))\n\n"),
                ])
            ],
            reply: {
                $0.url!.lastPathComponent == "approve"
                    ? (200, #"{"status":"ok","cycle_id":"c"}"#) : (200, #"{"messages":[]}"#)
            })
        let client = PebbleClient(
            address: home, store: MemoryLogins(login("old")), transport: web, now: { start }, sleep: { _ in })
        let person: () async -> String? = {
            await asked.wait()
            return "sam"
        }
        let chat = LiveChat(client: client, node: "n", id: "c1", time: { [clock] in clock.now }, person: person)
        let running = Task { await chat.run() }
        while chat.cards.isEmpty { await Task.yield() }
        chat.appeared("c")
        chat.showedAll("⚙ bash: ls", of: 0, in: "c")
        clock.now = changes ? 1 : 0.5
        let pressed = Task { try await chat.answer("c", .once, press: click) }
        await asked.isReached()
        next.open()
        await running.value
        // By now it was there for long enough, and the other text was read.
        if changes { chat.showedAll("⚙ bash: rm", of: 0, in: "c") }
        clock.now = 9
        asked.open()
        await #expect(throws: changes ? Obstacle.gone : .tooEarly) { try await pressed.value }
        #expect(await approvals(web).isEmpty)
    }

    /// The window was closed: nobody reads there.
    @Test func whatCannotBeSeenHasToBeReadAgain() async {
        let (chat, web) = await chat([request(item())]) { _ in (200, #"{"status":"ok","cycle_id":"c"}"#) }
        clock.now = 9
        #expect(chat.cards[0].obstacle(to: .once, by: "u1") == nil)
        chat.disappeared("c")
        await #expect(throws: Obstacle.tooEarly) { try await chat.answer("c", .once, press: click) }
        chat.appeared("c")
        clock.now = 19
        await #expect(throws: Obstacle.notAllShown) { try await chat.answer("c", .once, press: click) }
        #expect(await approvals(web).isEmpty)
    }

    /// Somebody else has logged in between the click and the answer.
    @Test func anAnswerIsNeverThatOfSomebodyElse() async {
        let (chat, web) = await chat([request(item())]) { _ in (200, Self.mode("auto")) }
        clock.now = 9
        await #expect(throws: PebbleError.signedOut) {
            try await chat.answer("c", .no, press: click, as: "somebody else")
        }
        await chat.refreshMode()
        await #expect(throws: PebbleError.signedOut) {
            try await chat.setMode(.auto, press: click, as: "somebody else")
        }
        #expect(await approvals(web).isEmpty)
        #expect(await web.told.filter { $0.hasPrefix("POST approval-mode") }.isEmpty)
    }

    // MARK: Mode

    private nonisolated static func mode(_ mode: String, _ more: String = "") -> String {
        #"{"ok":true,"mode":"\#(mode)","allowed":["ask","auto","full_access"],"judge":true,"never_asks":false\#(more)}"#
    }

    @Test func theModeIsWhatPebbleSays() async {
        let (chat, _) = await chat([]) { _ in (200, Self.mode("auto")) }
        #expect(chat.mode == nil)
        await chat.refreshMode()
        #expect(chat.mode == ApprovalMode(kind: .auto, allowed: [.ask, .auto, .fullAccess], hasJudge: true))
        #expect(chat.mode?.needsBanner == false)
    }

    /// Rule 9: a chat that may approve everything never looks like one that asks.
    @Test(arguments: [
        (200, mode("full_access"), ApprovalMode.Kind.fullAccess), (200, mode("dreaming"), .unknown),
        (200, #"{"ok":false,"mode":"ask"}"#, .unknown), (500, "{}", .unknown), (200, "nonsense", .unknown),
        (200, mode("ask").replacing(#""never_asks":false"#, with: #""never_asks":true"#), .neverAsks),
    ])
    func whatMayApproveByItselfHasABanner(_ status: Int, _ body: String, _ kind: ApprovalMode.Kind) async {
        let (chat, _) = await chat([]) { _ in (status, body) }
        await chat.refreshMode()
        #expect(chat.mode?.kind == kind && chat.mode?.needsBanner == true)
    }

    @Test func fullAccessNeedsAQuestionAndAPerson() async throws {
        let (chat, web) = await chat([]) {
            ($0.httpMethod == "GET") ? (200, Self.mode("ask")) : (200, Self.mode("full_access"))
        }
        await #expect(throws: Obstacle.notYours) { try await chat.setMode(.auto, press: click) }
        await chat.refreshMode()
        await #expect(throws: Obstacle.tooEarly) { try await chat.setMode(.fullAccess, press: click) }
        for press in [Press(source: .software), Press(source: .person, isHeld: true)] {
            await #expect(throws: Obstacle.self) {
                try await chat.setMode(.fullAccess, press: press, hasConfirmed: true)
            }
        }
        #expect(await web.told.filter { $0.hasPrefix("POST approval-mode") }.isEmpty)
        try await chat.setMode(.fullAccess, press: click, hasConfirmed: true)
        #expect(chat.mode?.kind == .fullAccess)
        #expect(await web.told.last == #"POST approval-mode {"mode":"full_access"}"#)
    }

    @Test func whatAsksLess() {
        let order: [ApprovalMode.Kind] = [.ask, .auto, .fullAccess, .neverAsks, .unknown]
        for (place, kind) in order.enumerated() {
            #expect(order.map { kind.asksLess(than: $0) } == order.indices.map { place > $0 })
        }
    }

    /// HTTP 200, and still nothing has changed.
    @Test func aChangeThatDidNotHappenIsAnError() async {
        let (chat, _) = await chat([]) { _ in (200, Self.mode("auto")) }
        await #expect(throws: PebbleError.self) { try await chat.setMode(.ask, press: click) }
        #expect(chat.mode?.kind == .auto)
    }

    /// Two ask at the same time, like the view and the first message.
    @Test func theOlderAnswerIsBetterThanNone() async {
        let (first, second, count) = (Gate(), Gate(), OSAllocatedUnfairLock(initialState: 0))
        let (chat, _) = await chat([]) { _ in
            let number = count.withLock {
                $0 += 1
                return $0
            }
            await (number == 1 ? first : second).wait()
            return (200, Self.mode(number == 1 ? "ask" : "auto"))
        }
        let older = Task { await chat.refreshMode() }
        await first.isReached()
        let newer = Task { await chat.refreshMode() }
        await second.isReached()
        first.open()
        await older.value
        #expect(chat.mode?.kind == .ask)
        second.open()
        await newer.value
        #expect(chat.mode?.kind == .auto)
    }

    /// Going back is the dangerous one to fail.
    @Test func aFailedChangeShowsWhatPebbleHas() async {
        let (chat, _) = await chat([]) { ($0.httpMethod == "GET") ? (200, Self.mode("full_access")) : (500, "{}") }
        await #expect(throws: PebbleError.self) { try await chat.setMode(.ask, press: Press(source: .software)) }
        #expect(chat.mode?.kind == .fullAccess)
    }
}
