import Foundation
import PebbleProtocol
import Testing
import os

@testable import PebbleKit

@MainActor @Suite(.timeLimit(.minutes(1))) struct ChatListTests {
    private nonisolated static func row(_ id: String, _ title: String, kind: String = "interactive") -> String {
        #"{"ws_id":"\#(id)","node_id":"node-1","kind":"\#(kind)","state":"","persona":"","project_id":"","#
            + #""updated":"2027-01-01T10:00:00","title":"\#(title)"}"#
    }
    private nonisolated static func list(pinned: [String] = [], recent: [String]) -> String {
        #"{"pinned":[\#(pinned.joined(separator: ","))],"recent":[\#(recent.joined(separator: ","))]}"#
    }
    private func client(_ web: FakeStreams) -> PebbleClient {
        PebbleClient(
            address: home, store: MemoryLogins(login("old")), transport: web, now: { start }, sleep: { _ in })
    }
    /// Plays these events into a list.
    private func play(_ events: [String], _ lists: [String]) async -> (ChatList, FakeStreams) {
        let left = OSAllocatedUnfairLock(initialState: lists)
        let web = FakeStreams(
            [.init(lines: events.map { .text("data: \($0)\n\n") })],
            reply: { _ in (200, left.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }) })
        let list = ChatList(client: client(web))
        await list.run()
        return (list, web)
    }
    private let snapshot =
        #"{"type":"snapshot","nodes":[{"workstreams":[{"id":"a","state":"running"},{"id":"other","state":"idle"}]}]}"#

    /// Pebble tells about the chats of everybody. Only the own ones are shown.
    @Test func onlyTheOwnChatsWithWhatTheyDo() async {
        let (list, web) = await play(
            [
                snapshot, #"{"type":"cluster_state","ws_id":"b","state":"attention"}"#,
                #"{"type":"cluster_state","ws_id":"other","state":"error"}"#,
                #"{"type":"ws_created","ws_id":"other2","user_id":"kim"}"#,
                #"{"type":"cluster_state","ws_id":"other2","state":"running"}"#,
                #"{"type":"ws_rename","ws_id":"b","name":"Green tea"}"#, #"{"type":"new_thing"}"#,
            ],
            [
                Self.list(
                    pinned: [Self.row("a", "One", kind: "coordinator")],
                    recent: [Self.row("b", "Two"), Self.row("c", "")])
            ])
        #expect(list.pinned.map(\.title) == ["One"] && list.pinned[0].isCoordinator)
        #expect(list.pinned[0].activity == .running)
        #expect(list.recent.map(\.title) == ["Green tea", ""])
        #expect(list.recent.map(\.activity) == [.attention, nil] && !list.recent[0].isCoordinator)
        #expect(list.recent[0].updated == Date(timeIntervalSince1970: 1_798_797_600))
        #expect(await web.told == ["GET history"])
    }

    @Test func aClosedChatStaysInTheList() async {
        let (list, _) = await play(
            [snapshot, #"{"type":"ws_closed","ws_id":"a"}"#], [Self.list(recent: [Self.row("a", "One")])])
        #expect(list.recent.map(\.id) == ["a"] && list.recent[0].activity == nil)
    }

    @Test func whatANewChatCanBeginWith() async {
        let web = FakeWeb { request in
            switch request.url!.lastPathComponent {
            case "models":
                let rows = #"{"alias":"big","model":"big-4","provider":"x"},{"alias":""}"#
                return (200, #"{"models":[\#(rows)],"default_alias":"small","coordinator_default_alias":"big"}"#, [:])
            case "projects": return (200, #"{"projects":[{"project_id":"p","name":"Tea"},{"project_id":"q"}]}"#, [:])
            default: return (200, #"{"mode":"auto","from_server":true,"judge":true,"never_asks":true}"#, [:])
            }
        }
        let client = PebbleClient(address: home, store: MemoryLogins(login("old")), transport: web, now: { start })
        let choices = await client.startChoices()
        #expect(choices.models == [.init(id: "big", model: "big-4")])
        #expect(choices.usualModel == "small" && choices.usualCoordinatorModel == "big")
        #expect(choices.projects.map(\.name) == ["Tea", "q"])
        #expect(choices.usualMode == .auto && choices.hasJudge && choices.mayNeverAsk)
        // Not everybody may see everything.
        let less = FakeWeb { request in
            request.url!.lastPathComponent == "models"
                ? (200, #"{"models":[{"alias":"big","model":"big"}]}"#, [:]) : (403, "{}", [:])
        }
        let other = PebbleClient(address: home, store: MemoryLogins(login("old")), transport: less, now: { start })
        let few = await other.startChoices()
        #expect(
            few.models.count == 1 && few.usualModel == nil && few.projects.isEmpty && few.usualMode == nil
                && !few.mayNeverAsk)
    }

    /// Pebble lists a chat only after its first message.
    @Test func aNewChatComesWithItsFirstMessage() async {
        let (list, web) = await play(
            [
                snapshot, #"{"type":"ws_created","ws_id":"n","user_id":"sam"}"#,
                #"{"type":"cluster_state","ws_id":"n","state":"running"}"#,
                #"{"type":"cluster_state","ws_id":"n","state":"idle"}"#,
            ], [Self.list(recent: []), Self.list(recent: [Self.row("n", "New")])])
        #expect(list.recent.map(\.title) == ["New"] && list.recent[0].activity == .idle)
        #expect(await web.told.count == 2)
    }

    /// After a loss pebble tells everything anew.
    @Test func aChatClosedMeanwhileIsNotOpen() async {
        let (list, _) = await play(
            [snapshot, #"{"type":"snapshot","nodes":[{"workstreams":[]}]}"#],
            [Self.list(recent: [Self.row("a", "One")])])
        #expect(list.recent.map(\.activity) == [nil])
    }

    @Test func aLateAnswerIsNotShown() async {
        let (gate, count) = (Gate(), OSAllocatedUnfairLock(initialState: 0))
        let web = FakeStreams(
            [],
            reply: { _ in
                let isFirst = count.withLock {
                    $0 += 1
                    return $0 == 1
                }
                if isFirst { await gate.wait() }
                return (200, Self.list(recent: [isFirst ? Self.row("old", "Old") : Self.row("new", "New")]))
            })
        let list = ChatList(client: client(web))
        let first = Task { await list.refresh() }
        await gate.isReached()
        await list.refresh()
        gate.open()
        await first.value
        #expect(list.recent.map(\.id) == ["new"])
    }

    @Test func withoutPebbleTheOldListStays() async {
        let fails = OSAllocatedUnfairLock(initialState: false)
        let web = FakeStreams(
            [],
            reply: { _ in
                if fails.withLock({ $0 }) { throw URLError(.timedOut) }
                return (200, Self.list(recent: [Self.row("a", "One")]))
            })
        let list = ChatList(client: client(web))
        await list.refresh()
        fails.withLock { $0 = true }
        await list.refresh()
        #expect(list.recent.map(\.id) == ["a"])
    }

    @Test func pinning() async throws {
        let (list, web) = await play([], [Self.list(recent: [Self.row("a", "One")])])
        try await list.pin("a", true)
        try await list.pin("a", false)
        #expect(await web.told == ["PUT a", "GET history", "DELETE a", "GET history"])
    }

    /// The message goes its own way: here pebble would cut it. And nothing here
    /// makes the chat approve by itself.
    @Test func aNewChatIsEmpty() async throws {
        let web = FakeStreams(
            [], answer: #"{"status":"ok","correlation_id":"n","target_node":"node-2","ws_id":"k"}"#)
        let list = ChatList(client: client(web))
        let chat = try await list.make(model: "small", project: "p")
        #expect(chat.id == "n" && chat.node == "node-2" && !chat.isCoordinator && chat.project == "p")
        let coordinator = try await list.make(isCoordinator: true)
        #expect(coordinator.id == "k" && coordinator.isCoordinator)
        let told = await web.told
        #expect(told == [#"POST new {"model":"small","project_id":"p"}"#, "POST new {}"])
        _ = try await list.make()
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct AttachmentTests {
    private func chat(_ web: FakeStreams, node: String? = "node-1") -> LiveChat {
        let client = PebbleClient(
            address: home, store: MemoryLogins(login("old")), transport: web, now: { start }, sleep: { _ in })
        return LiveChat(client: client, node: node, id: "c1")
    }

    @Test func aFileGoesWithItsMessage() async throws {
        let web = FakeStreams(
            [],
            reply: {
                $0.url!.lastPathComponent == "attachments"
                    ? (200, #"{"attachment_id":"f1","filename":"tea.pdf","kind":"pdf","size_bytes":3}"#)
                    : (200, #"{"status":"ok","attached_ids":["f1"],"dropped_attachment_ids":[]}"#)
            })
        let chat = chat(web)
        let file = try await chat.attach(Data("abc".utf8), name: "tea.pdf", type: "application/pdf")
        #expect(file.size == 3)
        await chat.run()
        try await chat.send("", [file])
        #expect(chat.chat.plain == ["you:  [pdf tea.pdf]"])
        #expect(await web.told.last == #"POST send {"attachment_ids":["f1"],"message":""}"#)
        try await chat.detach(file)
        #expect(await web.told.last == "DELETE f1")
    }

    /// The name comes from outside and must not write parts of its own.
    @Test func theFormOfAFile() {
        let form = FileForm(name: "a\"\r\nX: y\\.txt", type: "text/plain\r\nX: y", data: Data([0, 255]))
        let head =
            "--\(form.boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a___X: y_.txt\"\r\n"
            + "Content-Type: text/plain__X: y\r\n\r\n"
        #expect(form.body == Data(head.utf8) + [0, 255] + Data("\r\n--\(form.boundary)--\r\n".utf8))
    }

    /// Pebble keeps files for an hour. What did not go with the message is said.
    @Test func aFileThatWasGoneIsNamed() async throws {
        let web = FakeStreams([], answer: #"{"status":"ok","dropped_attachment_ids":["f1"]}"#)
        let data = #"{"attachment_id":"f1","filename":"tea.pdf","kind":"pdf"}"#
        let file = try #require(Attachment(JSONValue(Data(data.utf8))!))
        let chat = chat(web)
        await chat.run()
        try await chat.send("Look", [file])
        let shown = chat.chat.plain
        #expect(shown == ["you: Look [pdf tea.pdf]", "error: Not sent: tea.pdf"])
    }

    @Test func takingOutWhatIsGoneIsFine() async throws {
        let data = #"{"attachment_id":"f1"}"#
        let file = try #require(Attachment(JSONValue(Data(data.utf8))!))
        try await chat(FakeStreams([], reply: { _ in (404, "{}") })).detach(file)
        await #expect(throws: PebbleError.self) {
            try await chat(FakeStreams([], reply: { _ in (500, "{}") })).detach(file)
        }
    }

    // MARK: Where a chat runs

    private nonisolated static let moved: FakeStreams.Reply = { request in
        switch (request.url!.lastPathComponent, request.url!.path().contains("node-2")) {
        case ("route", _): (200, #"{"node_id":"node-2"}"#)
        case ("open", false): (502, "{}")
        default: (200, #"{"messages":[]}"#)
        }
    }

    /// The computer it ran on is gone: pebble names another one.
    @Test(arguments: ["node-1", ""]) func aChatIsFoundAgain(_ node: String) async {
        let web = FakeStreams([.init(lines: [.text("data: {}\n\n")])], reply: Self.moved)
        await chat(web, node: node).run()
        #expect(await web.told.suffix(3) == ["GET route", "POST open", "GET history"])
        #expect(await web.asked.first?.url?.path() == "/node/node-2/v1/api/workstreams/c1/events")
    }

    /// No other place, no permission, or a coordinator: nothing to look for.
    @Test func otherwiseItSaysWhy() async {
        for (node, status, route) in [("node-2", 404, true), ("node-1", 403, false), (nil, 404, false)] {
            let web = FakeStreams(
                [],
                reply: {
                    $0.url!.lastPathComponent == "route" ? (200, #"{"node_id":"node-2"}"#) : (status, "{}")
                })
            let chat = chat(web, node: node)
            await chat.run()
            #expect(chat.connection == .ended(.refused(status: status, message: "")))
            #expect(await web.told.contains("GET route") == route)
            // After 404 everything is tried once more, but never twice at the same place.
            #expect(await web.told.count { $0 == "POST open" } == (status == 404 ? 2 : 1))
        }
    }
}
