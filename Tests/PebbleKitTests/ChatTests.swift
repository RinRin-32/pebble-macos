import Foundation
import PebbleProtocol
import Testing
import os

@testable import PebbleKit

/// A chat as a throwaway pebble with a made-up model sent it: what was asked,
/// what was answered, and the events between.
struct Recording {
    private(set) var lines: [JSONValue]

    init(_ name: String) throws {
        let url = try #require(
            Bundle.module.url(forResource: name, withExtension: "jsonl", subdirectory: "Recordings"))
        lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map {
            try #require(JSONValue(Data($0.utf8)))
        }
    }

    /// Goes through it like the app would, and shows the chat after each line.
    func play(_ look: (JSONValue, Chat) -> Void = { _, _ in }) -> Chat {
        var (chat, id, sent) = (Chat(), 0, "")
        for (place, line) in lines.enumerated() {
            if line["asked"]?.string == "send" {
                sent = line["body"]?["message"]?.string ?? ""
                chat.send(sent)
            }
            if line["answer"]?.string == "send" {
                if line["body"]?["status"]?.string == "ok" { chat.confirmSent() }
                if line["body"]?["status"]?.string == "queued" {
                    chat.queueSent(line["body"]?["msg_id"]?.string, sent, isParked: false)
                }
            }
            if let event = event(line) {
                id = event.id ?? id
                if chat.take(event) == .loadHistory { chat.load(history(after: place, until: id)) }
            }
            look(line, chat)
        }
        return chat
    }

    func event(_ line: JSONValue) -> ServerEvent? {
        guard let data = line["data"], let bytes = try? JSONEncoder().encode(data) else { return nil }
        return ServerEvent(id: line["id"]?.int, name: "", data: bytes)
    }

    /// What pebble would have said at that moment: the next history, up to the event.
    private func history(after place: Int, until id: Int) -> JSONValue {
        let rows = lines[place...].first { $0["answer"]?.string == "history" }?["body"]?["messages"]?.array ?? []
        return .object(["messages": .array(rows.filter { ($0["event_id"]?.int ?? 0) <= id })])
    }

    var lastHistory: JSONValue { lines.last { $0["answer"]?.string == "history" }?["body"] ?? .null }
}

extension Chat {
    /// The chat as short lines, to compare and to read.
    var plain: [String] {
        entries.map {
            switch $0.content {
            case .message(let message):
                "you: \(message.text)" + message.files.map { " [\($0.kind) \($0.name)]" }.joined()
            case .answer(let answer):
                (answer.reasoning.isEmpty ? "" : "(\(answer.reasoning.trimmed)) ") + "pebble: \(answer.text.trimmed)"
                    + (answer.isGrowing ? "…" : "")
            case .step(let step): "\(step.tool) \(step.state): \(step.output.trimmed)"
            case .note(let kind, let text): "\(kind): \(text.prefix(20))"
            }
        }
    }
}

extension String {
    fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

private func take(_ chat: inout Chat, _ json: String, id: Int? = nil) -> Chat.Next {
    chat.take(ServerEvent(id: id, name: "", data: Data(json.utf8)))
}

struct RecordedChatTests {
    /// The best judge is pebble itself: what the events build is what its history
    /// says afterwards.
    @Test(arguments: ["approve", "always", "queue", "card-again", "snapshot", "rewind"])
    func theEventsBuildWhatTheHistorySays(_ name: String) throws {
        let recording = try Recording(name)
        let live = recording.play()
        var loaded = Chat()
        loaded.load(recording.lastHistory)
        // Pebble adds a hint for the model to the result it stores, and does not send it.
        let hint = "\n\n⚠ `bash` failed the same way twice"
        #expect(live.plain == loaded.plain.map { $0.components(separatedBy: hint)[0] })
        #expect(live.activity == .idle && live.cards.isEmpty && live.queued.isEmpty && live.sending == nil)
        #expect(Set(live.entries.map(\.id)).count == live.entries.count)
        #expect(name == "rewind" ? live.entries.isEmpty : live.entries.count > 1)
    }

    @Test func nothingIsUnknown() throws {
        for name in ["approve", "always", "queue", "card-again", "snapshot", "rewind", "stop", "force-stop", "fail"] {
            #expect(try Recording(name).play().plain.filter { $0.hasPrefix("unknown") } == [])
        }
    }

    @Test func aQuestionAndItsAnswer() throws {
        var seen: [String] = []
        let recording = try Recording("rewind")
        _ = recording.play { _, chat in if seen.last != chat.plain.last { seen.append(chat.plain.last ?? "-") } }
        #expect(seen.first == "you: PLAIN How long does tea take?")
        #expect(seen.contains { $0.hasPrefix("(Two") && $0.hasSuffix("…") })
        // Answered, once more with "retry", then gone back.
        #expect(seen.filter { $0.hasSuffix("```") }.count == 2 && seen.last == "-")
    }

    @Test func aCommandWithItsCard() throws {
        var states: [String] = []
        var cards: [Card] = []
        let chat = try Recording("approve").play { _, chat in
            if case .step(let step)? = chat.entries.last?.content, states.last != "\(step.state) \(step.output)" {
                states.append("\(step.state) \(step.output)")
            }
            if let card = chat.cards.first, cards.last != card { cards.append(card) }
        }
        #expect(states == ["waiting ", "running ", "running one\n", "running one\ntwo\n", "done one\ntwo"])
        let card = try #require(cards.first)
        #expect(cards.count == 1 && card.id.count == 32 && card.isJudging)
        #expect(card.items.map(\.title) == ["⚙ bash: echo one; sleep 1; echo two"])
        #expect(card.items.first?.verdict?.risk == "medium" && card.items.first?.isAsked == true)
        #expect(chat.model == "default" && chat.fullness == 0.032)
    }

    @Test func aNoIsShownOnEveryStep() throws {
        var refused: [String] = []
        _ = try Recording("always").play { line, chat in
            if line["asked"]?.string == "send", refused.isEmpty { refused = chat.plain }
            if line["asked"]?.string == "send" { refused = refused.count > 1 ? refused : chat.plain }
        }
        #expect(refused.filter { $0.hasPrefix("bash refused: Denied by user: Not today") }.count == 2)
    }

    /// After a new connection the open card comes again. It must not be there twice.
    @Test func anOpenCardComesBackOnce() throws {
        var counts: [Int] = []
        _ = try Recording("card-again").play { _, chat in
            if counts.last != chat.cards.count { counts.append(chat.cards.count) }
        }
        #expect(counts == [0, 1, 0])
    }

    /// Typed while pebble was working. It comes back as a note for the model.
    @Test func aQueuedMessageIsTheOneOfThePerson() throws {
        var waited = false
        let chat = try Recording("queue").play { _, chat in
            if chat.queued.map(\.text) == ["And PLAIN after that"] { waited = true }
        }
        #expect(waited && chat.plain.filter { $0 == "you: And PLAIN after that" }.count == 1)
    }

    @Test func stoppingCanNeedForce() throws {
        var chat = try Recording("stop").play()
        #expect(chat.isStopping && chat.isBusy)
        #expect(chat.dropQueued() == ["And PLAIN after that"])
        #expect(chat.queued.isEmpty)
        chat = try Recording("force-stop").play()
        #expect(!chat.isStopping && !chat.isBusy)
        #expect(chat.plain.last?.hasPrefix("pebble: word0") == true && chat.plain.last?.hasSuffix("…") == false)
    }

    @Test func anError() throws {
        let chat = try Recording("fail").play()
        #expect(chat.plain == ["you: FAIL now", "error: BadRequestError: Err"])
        #expect(chat.activity == .error && !chat.isBusy)
    }
}

struct ChatEventTests {
    @Test func whatIsNotKnownIsShown() {
        var chat = Chat()
        for json in [#"{"type":"new_thing"}"#, "no json", #"{"type":"state_change","state":"dreaming"}"#] {
            #expect(take(&chat, json) == .goOn)
        }
        #expect(chat.plain == ["unknown: new_thing", "unknown: no json", "unknown: state dreaming"])
        chat.load(.object(["messages": .array([.object(["role": .string("robot"), "content": .string("hi")])])]))
        #expect(chat.plain == ["unknown: robot: hi"])
    }

    /// The history was loaded while events were on their way.
    @Test func whatTheHistoryHasIsNotAddedAgain() {
        var chat = Chat()
        let row: [String: JSONValue] = ["role": .string("assistant"), "content": .string("Tea."), "event_id": .int(7)]
        chat.load(.object(["messages": .array([.object(row)])]))
        #expect(take(&chat, #"{"type":"content","text":"Tea."}"#, id: 7) == .goOn)
        #expect(take(&chat, #"{"type":"state_change","state":"running"}"#, id: 6) == .goOn)
        #expect(take(&chat, #"{"type":"content","text":"More"}"#, id: 8) == .goOn)
        #expect(chat.plain == ["pebble: Tea.", "pebble: More…"] && chat.activity == .running)
    }

    private func rows(_ rows: String, cursor: String = "null") -> JSONValue {
        JSONValue(Data(#"{"messages":[\#(rows)],"cursor":\#(cursor)}"#.utf8))!
    }
    private let tea = #"{"role":"user","content":"Tea?"}"#
    private let yes = #"{"role":"assistant","content":"Yes, now."}"#
    private func ids(_ chat: Chat) -> [String: Int] {
        Dictionary(zip(chat.plain, chat.entries.map(\.id)), uniquingKeysWith: { first, _ in first })
    }

    private let look =
        #"{"role":"user","content":"Look","attachments":[{"attachment_id":"f","kind":"text","filename":"a.txt"}]}"#

    @Test func theHistoryBringsTheFiles() {
        var chat = Chat()
        chat.load(rows(look))
        guard case .message(let message)? = chat.entries.first?.content else { return #expect(Bool(false)) }
        #expect(message.text == "Look" && message.files.map(\.name) == ["a.txt"] && message.files[0].kind == "text")
    }

    /// The answer to `send` got lost. The history says whether it arrived.
    @Test func aMessageIsFoundWithoutTheFileThatPebbleDropped() {
        func file(_ name: String) -> Chat.File {
            Chat.File(.object(["kind": .string("text"), "filename": .string(name)]))
        }
        let without = #"{"role":"user","content":"Look"}"#
        for (history, name, hasArrived) in [(look, "a.txt", true), (without, "a.txt", true), (look, "b.txt", false)] {
            var chat = Chat()
            chat.load(rows(""))
            chat.send("Look", files: [file(name)])
            chat.load(rows(history))
            #expect((chat.sending == nil) == hasArrived)
        }
    }

    /// The phone loads again at each return. The chat must not jump.
    @Test func loadingAgainKeepsThePlace() {
        var chat = Chat()
        chat.load(rows(#"{"role":"user","content":"Old"},"# + tea))
        _ = take(&chat, #"{"type":"info","message":"Only live"}"#)
        _ = take(&chat, #"{"type":"tool_info","items":[{"call_id":"a","func_name":"bash"}]}"#)
        _ = take(&chat, #"{"type":"content","text":"Yes"}"#)
        let before = ids(chat)
        // The oldest fell out, the note is not in the history, a message came from elsewhere.
        let step = #"{"role":"assistant","content":"","tool_calls":[{"id":"a","name":"bash","arguments":"ls"}]}"#
        let result = #"{"role":"tool","tool_call_id":"a","content":"one"}"#
        chat.load(rows([tea, step, result, yes, #"{"role":"user","content":"From the Mac"}"#].joined(separator: ",")))
        let after = ids(chat)
        #expect(chat.plain == ["you: Tea?", "bash done: one", "pebble: Yes, now.", "you: From the Mac"])
        #expect(after["you: Tea?"] == before["you: Tea?"])
        #expect(after["bash done: one"] == before["bash running: "])
        #expect(after["pebble: Yes, now."] == before["pebble: Yes…"])
        #expect(!before.values.contains(after["you: From the Mac"]!))
        #expect(Set(after.values).count == 4)
    }

    /// The history does not have the answer that is being written.
    @Test func anUnfinishedAnswerKeepsItsPlace() {
        var chat = Chat()
        chat.load(rows(tea))
        _ = take(&chat, #"{"type":"content","text":"Yes"}"#)
        let id = chat.entries[1].id
        chat.load(rows(tea))
        #expect(chat.plain == ["you: Tea?"])
        _ = take(&chat, #"{"type":"in_progress_snapshot","content":"Yes, now"}"#)
        #expect(chat.plain == ["you: Tea?", "pebble: Yes, now…"] && chat.entries[1].id == id)
        _ = take(&chat, #"{"type":"stream_end"}"#)
        _ = take(&chat, #"{"type":"content","text":"More"}"#)
        #expect(Set(chat.entries.map(\.id)).count == 3)
    }

    /// Pebble has the message, but its answer to `send` is still on its way.
    @Test func aSentMessageIsThereOnce() {
        var chat = Chat()
        chat.load(rows(tea + "," + yes))
        chat.send("Tea?")
        // The one from before is not the new one.
        chat.load(rows(tea + "," + yes))
        #expect(chat.sending?.text == "Tea?")
        chat.load(rows(tea + "," + yes + "," + tea))
        #expect(chat.sending == nil)
        chat.confirmSent()
        #expect(chat.plain == ["you: Tea?", "pebble: Yes, now.", "you: Tea?"])
        // Nothing to compare with before the first history.
        var new = Chat()
        new.send("Tea?")
        new.load(rows(tea))
        #expect(new.sending?.text == "Tea?")
    }

    /// A turn began, so the message seemed to have arrived. The history knows.
    @Test(arguments: [true, false]) func theHistoryDecidesAboutASentMessage(_ hasArrived: Bool) {
        var chat = Chat()
        chat.load(rows(yes))
        chat.send("Tea?")
        _ = take(&chat, #"{"type":"turn_start"}"#)
        #expect(chat.plain == ["pebble: Yes, now.", "you: Tea?"] && chat.isSending)
        chat.load(rows(yes + (hasArrived ? "," + tea : "")))
        #expect(chat.sending?.text == (hasArrived ? nil : "Tea?"))
        chat.confirmSent()
        #expect(chat.plain == ["pebble: Yes, now.", "you: Tea?"] && !chat.isSending)
    }

    /// The message above the running answer goes, and the answer runs on.
    @Test func takingAMessageOutDoesNotTearTheAnswer() {
        var chat = Chat()
        chat.send("Tea?")
        for json in [#"{"type":"turn_start"}"#, #"{"type":"content","text":"For "}"#] { _ = take(&chat, json) }
        chat.takeBackSent()
        _ = take(&chat, #"{"type":"content","text":"Kim"}"#)
        #expect(chat.plain == ["pebble: For Kim…"])
    }

    private func ask(_ name: String) -> String {
        #"{"type":"approve_request","cycle_id":"\#(name)","items":[{"call_id":"\#(name)","needs_approval":true}]}"#
    }

    /// A view must not lose the card that stays open.
    @Test func afterALossOnlyTheOpenCardsStay() {
        var chat = Chat()
        for name in ["a", "b", "c"] { _ = take(&chat, ask(name)) }
        _ = take(&chat, #"{"type":"connected"}"#)
        #expect(chat.cards.map(\.id) == ["a", "b", "c"])
        for name in ["b", "d"] { _ = take(&chat, ask(name)) }
        #expect(chat.cards.map(\.id) == ["a", "b", "c", "d"])
        _ = take(&chat, #"{"type":"state_change","state":"attention"}"#)
        #expect(chat.cards.map(\.id) == ["b", "d"])
        _ = take(&chat, #"{"type":"state_change","state":"attention"}"#)
        #expect(chat.cards.map(\.id) == ["b", "d"])
    }

    /// Answered elsewhere while the app was away: no event says so any more.
    @Test func aCursorMeansThatNoCardIsOpen() {
        var chat = Chat()
        _ = take(&chat, ask("a"))
        chat.load(rows(tea))
        #expect(chat.cards.count == 1)
        chat.load(rows(tea, cursor: "0"))
        #expect(chat.cards.isEmpty)
        // The running turn is not in it. Without the events it is loaded at the end.
        #expect(take(&chat, #"{"type":"state_change","state":"idle"}"#) == .goOn)
        chat.load(rows(tea, cursor: "0"), isListening: true)
        #expect(take(&chat, #"{"type":"state_change","state":"idle"}"#) == .loadHistory)
    }

    /// The answer was finished between the new connection and the loading.
    @Test func aLateSnapshotIsNotASecondAnswer() {
        var chat = Chat()
        chat.load(rows(tea + "," + yes))
        _ = take(&chat, #"{"type":"in_progress_snapshot","content":"Yes, n"}"#)
        #expect(chat.plain == ["you: Tea?", "pebble: Yes, now."])
        _ = take(&chat, #"{"type":"in_progress_snapshot","content":"No"}"#)
        #expect(chat.plain.last == "pebble: No…")
    }

    /// Sent during a command of pebble: it waits longer than that.
    @Test func aParkedMessageStays() {
        var chat = Chat()
        _ = take(&chat, #"{"type":"state_change","state":"running"}"#)
        chat.send("Tea?")
        _ = take(&chat, #"{"type":"message_queued","msg_id":"m","message":"Tea?"}"#)
        chat.queueSent("m", "Tea?", isParked: true)
        _ = take(&chat, #"{"type":"state_change","state":"idle"}"#)
        #expect(chat.queued.map(\.id) == ["m"])
        _ = take(&chat, #"{"type":"message_dispatched","msg_id":"m"}"#)
        #expect(chat.queued.isEmpty && chat.plain == ["you: Tea?"])
    }

    /// In a shared chat, stopping must not put the text of others into the box.
    @Test func onlyTheOwnWaitingTextComesBack() {
        var chat = Chat()
        _ = take(&chat, #"{"type":"state_change","state":"running"}"#)
        _ = take(&chat, #"{"type":"message_queued","msg_id":"k","message":"From Kim"}"#)
        chat.send("Mine")
        chat.queueSent("m", "Mine", isParked: false)
        #expect(chat.queued.map(\.isMine) == [false, true])
        #expect(chat.dropQueued() == ["Mine"] && chat.queued.isEmpty)
    }

    /// Written on the phone: no event has the message, only the history.
    @Test(arguments: [true, false]) func aTurnFromElsewhereIsLoaded(_ isOwn: Bool) {
        var chat = Chat()
        if isOwn { chat.send("Tea?") }
        _ = take(&chat, #"{"type":"state_change","state":"thinking"}"#)
        _ = take(&chat, #"{"type":"turn_start"}"#)
        if isOwn { chat.confirmSent() }
        _ = take(&chat, #"{"type":"state_change","state":"running"}"#)
        #expect(take(&chat, #"{"type":"state_change","state":"idle"}"#) == (isOwn ? .goOn : .loadHistory))
        // A message that began without having been seen here.
        _ = take(&chat, #"{"type":"message_dispatched","msg_id":"x"}"#)
        #expect(take(&chat, #"{"type":"state_change","state":"idle"}"#) == .loadHistory)
    }

    /// Loading in the middle of an answer would tear it.
    @Test func aGapIsFilledWhenTheAnswerIsDone() {
        var chat = Chat()
        #expect(take(&chat, #"{"type":"replay_truncated"}"#) == .loadHistory)
        _ = take(&chat, #"{"type":"state_change","state":"running"}"#)
        _ = take(&chat, #"{"type":"content","text":"a"}"#)
        #expect(take(&chat, #"{"type":"replay_truncated"}"#) == .goOn)
        #expect(take(&chat, #"{"type":"state_change","state":"idle"}"#) == .loadHistory)
        #expect(take(&chat, #"{"type":"state_change","state":"idle"}"#) == .goOn)
    }

    @Test func aSnapshotNeverMakesTheAnswerShorter() {
        var chat = Chat()
        _ = take(&chat, #"{"type":"content","text":"one two"}"#)
        _ = take(&chat, #"{"type":"in_progress_snapshot","content":"one","reasoning":""}"#)
        #expect(chat.plain == ["pebble: one two…"])
        _ = take(&chat, #"{"type":"in_progress_snapshot","content":"one two three","reasoning":""}"#)
        #expect(chat.plain == ["pebble: one two three…"])
    }

    /// Several agents can ask at the same time.
    @Test func eachAnswerClosesItsOwnCard() {
        var chat = Chat()
        for name in ["a", "b"] {
            let item = #"{"call_id":"\#(name)","func_name":"bash","needs_approval":true}"#
            _ = take(&chat, #"{"type":"approve_request","cycle_id":"\#(name)","items":[\#(item)]}"#)
        }
        _ = take(&chat, #"{"type":"approval_resolved","cycle_id":"b","approved":false,"call_ids":["b"]}"#)
        #expect(chat.cards.map(\.id) == ["a"])
        #expect(chat.plain == ["bash waiting: ", "bash refused: "])
        // Nothing can be open when pebble has finished.
        _ = take(&chat, #"{"type":"state_change","state":"idle"}"#)
        #expect(chat.cards.isEmpty)
    }

    @Test func runningOutputKeepsItsEnd() {
        var chat = Chat()
        _ = take(&chat, #"{"type":"tool_info","items":[{"call_id":"a","func_name":"bash"}]}"#)
        for _ in 0..<30 {
            let chunk = String(repeating: "x", count: 1000)
            _ = take(&chat, #"{"type":"tool_output_chunk","call_id":"a","chunk":"\#(chunk)"}"#)
        }
        _ = take(&chat, #"{"type":"tool_output_chunk","call_id":"a","chunk":"end"}"#)
        guard case .step(let step) = chat.entries[0].content else {
            Issue.record("no step")
            return
        }
        #expect(step.output.count == Chat.longestLiveOutput && step.output.hasSuffix("end"))
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct LiveChatTests {
    typealias Connection = FakeStreams.Connection
    static let gone = Connection(status: 404)

    private func chat(_ web: FakeStreams) -> LiveChat {
        let client = PebbleClient(
            address: home, store: MemoryLogins(login("old")), transport: web, now: { start }, sleep: { _ in })
        return LiveChat(client: client, node: "node-1", id: "c1")
    }
    /// The history is there, and the connection has ended.
    private func ready(_ web: FakeStreams) async -> LiveChat {
        let chat = chat(web)
        await chat.run()
        return chat
    }
    private func pebble(_ history: String = "[]", cursor: String = "null", send: String = #"{"status":"ok"}"#)
        -> FakeStreams.Reply
    {
        { request in
            switch request.url!.lastPathComponent {
            case "history": return (200, #"{"messages":\#(history),"cursor":\#(cursor)}"#)
            case "send", "cancel", "retry": return (200, send)
            default: return (200, "{}")
            }
        }
    }

    @Test func opensLoadsAndListensFromThere() async {
        let web = FakeStreams(
            [Connection(lines: [.text("id: 8\ndata: {\"type\":\"content\",\"text\":\"Yes\"}\n\n")])],
            reply: pebble(#"[{"role":"user","content":"Tea?","event_id":7}]"#, cursor: "0"))
        let chat = chat(web)
        await chat.run()
        #expect(chat.chat.plain == ["you: Tea?", "pebble: Yes…"])
        #expect(await web.told == ["POST open", "GET history"])
        #expect(await web.resumed == ["0", "8"])
        #expect(
            await web.asked.first?.url?.path() == "/node/node-1/v1/api/workstreams/c1/events")
        #expect(chat.connection == .ended(.refused(status: 418, message: "")))
    }

    /// The app was away and comes back.
    @Test func beginningAgainIsNotConnectedYet() async {
        let gate = Gate()
        let isSecond = OSAllocatedUnfairLock(initialState: false)
        let web = FakeStreams(
            [Connection(lines: [.text("data: {}\n\n")]), Connection(lines: [.text("data: {}\n\n")])],
            reply: { _ in
                if isSecond.withLock({ $0 }) { await gate.wait() }
                return (200, #"{"messages":[{"role":"user","content":"Tea?"}]}"#)
            })
        let chat = chat(web)
        await chat.run()
        #expect(chat.connection != .connecting)
        isSecond.withLock { $0 = true }
        let again = Task { await chat.run() }
        await gate.isReached()
        #expect(chat.connection == .connecting)
        // It was stopped meanwhile: what comes now is old.
        let before = chat.chat
        again.cancel()
        gate.open()
        await again.value
        #expect(chat.chat == before && chat.connection == .connecting)
    }

    /// Loaded while listening, the history can lack the running turn. At its end it is loaded again.
    @Test func whatTheHistoryLeavesOutComesAtTheEnd() async {
        let lines = [#"{"type":"replay_truncated"}"#, #"{"type":"state_change","state":"idle"}"#]
        let web = FakeStreams(
            [Connection(lines: lines.map { .text("data: \($0)\n\n") })], reply: pebble(cursor: "0"))
        await chat(web).run()
        #expect(await web.told.filter { $0 == "GET history" }.count == 3)
    }

    /// The lid was closed, and the chat went on from the phone. Without an id to go
    /// on behind, pebble does not say that something was missed.
    @Test(arguments: [false, true]) func afterALossNothingIsMissing(_ hasID: Bool) async {
        let count = OSAllocatedUnfairLock(initialState: 0)
        let tea = #"{"role":"user","content":"Tea?"}"#
        let event = Connection(lines: [.text((hasID ? "id: 4\n" : "") + "data: {\"type\":\"turn_end\"}\n\n")])
        let web = FakeStreams(
            [event, event, event],
            reply: { request in
                guard request.url!.lastPathComponent == "history" else { return (200, "{}") }
                let isFirst = count.withLock {
                    $0 += 1
                    return $0 == 1
                }
                return (200, #"{"messages":[\#(isFirst ? "" : tea)],"cursor":null}"#)
            })
        let chat = chat(web)
        await chat.run()
        #expect(chat.chat.plain == (hasID ? [] : ["you: Tea?"]))
        #expect(await web.resumed.prefix(2) == [nil, hasID ? "4" : nil])
    }

    /// Somebody else's turn began just then. A clear no from pebble counts.
    @Test(arguments: [
        (200, "queue_full", LiveChat.Problem.queueFull), (200, "busy", .busy), (409, "cross_user_interjection", .busy),
    ])
    func aRefusedMessageComesBack(_ status: Int, _ answer: String, _ problem: LiveChat.Problem) async {
        let (chat, sent) = await sendDuringATurn { (status, #"{"status":"\#(answer)"}"#) }
        await #expect(throws: problem) { try await sent.value }
        #expect(chat.chat.plain == ["pebble: For Kim…"] && !chat.chat.isSending)
    }

    /// Without an answer, the turn that began says that it did arrive.
    @Test func aTurnCountsWithoutAnAnswer() async throws {
        let (chat, sent) = await sendDuringATurn { throw URLError(.timedOut) }
        #expect(try await sent.value == .working)
        #expect(chat.chat.plain == ["you: Tea?", "pebble: For Kim…"] && !chat.chat.isSending)
    }

    @Test func itWaitsBehindTheTurnOfSomebodyElse() async throws {
        let (chat, sent) = await sendDuringATurn { (200, #"{"status":"queued","msg_id":"m"}"#) }
        #expect(try await sent.value == .queued)
        #expect(chat.chat.plain == ["pebble: For Kim…"] && chat.chat.queued.map(\.id) == ["m"])
    }

    /// A turn begins while pebble still thinks about the message.
    private func sendDuringATurn(_ answer: @escaping @Sendable () throws -> (Int, String)) async
        -> (LiveChat, Task<LiveChat.Sent, any Error>)
    {
        let (begin, reply) = (Gate(), Gate())
        let events = #"data: {"type":"turn_start"}"# + "\n\n" + #"data: {"type":"content","text":"For Kim"}"# + "\n\n"
        let web = FakeStreams(
            [Connection(lines: [.wait { await begin.wait() }, .text(events)])],
            reply: {
                guard $0.url!.lastPathComponent == "send" else { return (200, #"{"messages":[]}"#) }
                await reply.wait()
                return try answer()
            })
        let chat = chat(web)
        let running = Task { await chat.run() }
        await begin.isReached()
        let sent = Task { try await chat.send("Tea?") }
        await reply.isReached()
        begin.open()
        while chat.chat.entries.count < 2 { await Task.yield() }
        await #expect(throws: LiveChat.Problem.busy) { try await chat.send("Once more") }
        reply.open()
        _ = await sent.result
        await running.value
        return (chat, sent)
    }

    /// Pebble closes chats nobody uses. Opening it once more is enough, or never.
    @Test func opensAgainOnceWhenTheChatIsNotOpen() async {
        let ping = Connection(lines: [
            .text(": ping\n\n"), .text("event: error\ndata: Upstream returned status 404\n\n"),
        ])
        let web = FakeStreams([Self.gone, ping, Self.gone, Connection()], reply: pebble())
        let chat = chat(web)
        await chat.run()
        #expect(await web.told.filter { $0 == "POST open" }.count == 3)
        #expect(chat.connection == .ended(.refused(status: 404, message: "")))
    }

    @Test func triesAgainWhenTheHistoryDoesNotCome() async {
        let count = OSAllocatedUnfairLock(initialState: 0)
        let web = FakeStreams(
            [],
            reply: { request in
                guard request.url!.lastPathComponent == "history" else { return (200, "{}") }
                if count.withLock({
                    $0 += 1
                    return $0
                }) < 3 {
                    throw URLError(.timedOut)
                }
                return (200, #"{"messages":[]}"#)
            })
        let chat = chat(web)
        await chat.run()
        #expect(count.withLock { $0 } == 3)
        #expect(chat.connection == .ended(.refused(status: 418, message: "")))
    }

    /// A line that breaks at once, again and again, in a chat where nothing happens.
    @Test(arguments: [false, true]) func aBadLineWaitsLongerEachTime(_ isGood: Bool) async {
        let waited = OSAllocatedUnfairLock(initialState: [Double]())
        let now = OSAllocatedUnfairLock(initialState: 0.0)
        // The first breaks, the second stays until nobody listens any more.
        let gate = Gate()
        let begin = FakeStreams.Line.text("data: {}\n\n")
        let pair = [Connection(lines: [begin]), Connection(lines: [begin, .wait { await gate.wait() }])]
        let web = FakeStreams(Array(repeating: pair, count: 6).flatMap { $0 }, reply: pebble())
        let client = PebbleClient(
            address: home, store: MemoryLogins(login("old")), transport: web, now: { start },
            sleep: { time in waited.withLock { $0.append(time / .seconds(1)) } })
        let chat = LiveChat(
            client: client, node: "node-1", id: "c1",
            time: {
                now.withLock {
                    $0 += isGood ? 60 : 0
                    return $0
                }
            })
        await chat.run()
        gate.open()
        let longest = waited.withLock { $0.max()! }
        #expect(isGood ? longest < 3 : longest > 10)
    }

    /// Nobody could tell whether the message is in the history already.
    @Test func nothingIsSentBeforeTheHistory() async {
        let web = FakeStreams([], reply: pebble())
        await #expect(throws: LiveChat.Problem.notReady) { try await chat(web).send("Tea?") }
        #expect(await web.told.isEmpty)
    }

    @Test func aMessageThatDidNotGoOutIsNotShown() async {
        for (answer, problem) in [("queue_full", LiveChat.Problem.queueFull), ("busy", .busy)] {
            let chat = await ready(FakeStreams([], reply: pebble(send: #"{"status":"\#(answer)"}"#)))
            await #expect(throws: problem) { try await chat.send("Tea?") }
            #expect(chat.chat.entries.isEmpty && chat.chat.sending == nil)
        }
        let offline = await ready(
            FakeStreams(
                [],
                reply: {
                    if $0.url!.lastPathComponent == "send" { throw URLError(.timedOut) }
                    return (200, "{}")
                }))
        await #expect(throws: PebbleError.unreachable(.timedOut)) { try await offline.send("Tea?") }
        #expect(offline.chat.entries.isEmpty)
    }

    @Test func sentAndQueued() async throws {
        let sent = await ready(FakeStreams([], reply: pebble()))
        #expect(try await sent.send(" Tea?\n") == .working)
        #expect(sent.chat.plain == ["you: Tea?"])
        let web = FakeStreams([], reply: pebble(send: #"{"status":"queued","msg_id":"m1"}"#))
        let queued = await ready(web)
        #expect(try await queued.send("Tea?") == .queued)
        #expect(
            queued.chat.queued == [Chat.Queued(id: "m1", text: "Tea?", isMine: true)] && queued.chat.entries.isEmpty)
        #expect(await web.told.last == #"POST send {"attachment_ids":[],"message":"Tea?"}"#)
    }

    @Test func stoppingGivesBackWhatWaited() async throws {
        let web = FakeStreams(
            [],
            reply: {
                $0.url!.lastPathComponent == "send"
                    ? (200, #"{"status":"queued","msg_id":"m1"}"#)
                    : (200, #"{"status":"ok","dropped":{"queued_messages":{"count":1},"was_running":true}}"#)
            })
        let chat = await ready(web)
        _ = try await chat.send("Tea?")
        #expect(try await chat.stop(force: true) == ["Tea?"])
        #expect(chat.chat.queued.isEmpty)
        #expect(await web.told.last == #"POST cancel {"force":true}"#)
    }

    @Test func busyIsSaidWithSuccess() async {
        let chat = chat(FakeStreams([], reply: pebble(send: #"{"status":"busy"}"#)))
        await #expect(throws: LiveChat.Problem.busy) { try await chat.retry() }
    }
}
