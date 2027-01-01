import Foundation
import Testing
import os

@testable import PebbleKit

private func parse(_ text: String) throws -> [ServerEvent] {
    var parser = EventParser()
    return try text.utf8.compactMap { try parser.take($0) }
}

private func event(_ data: String, id: Int? = nil, name: String = "") -> ServerEvent {
    ServerEvent(id: id, name: name, data: Data(data.utf8))
}

struct EventParserTests {
    @Test(arguments: ["\n", "\r\n", "\r"])
    func readsEveryKindOfLineEnd(_ end: String) throws {
        let text = ["retry: 3000", "", ": ping", "", "id: 0", "data: {\"a\":1}", "", "data:x", "data: y", "", ""]
        #expect(try parse(text.joined(separator: end)) == [event("{\"a\":1}", id: 0), event("x\ny")])
    }

    @Test func keepsTextInAnyLanguage() throws {
        #expect(try parse("id: 7\ndata: Grüße 京都: 1\n\n") == [event("Grüße 京都: 1", id: 7)])
    }

    @Test func half() throws {
        #expect(try parse("data: cut off").isEmpty)
        #expect(try parse("data: cut off\n").isEmpty)
        #expect(try parse("event: error\nid: x\ndata\n\ndata: next\n\n") == [event("", name: "error"), event("next")])
    }

    @Test func aStreamWithoutEndDoesNotFillTheMemory() throws {
        var parser = EventParser(limit: 100)
        for _ in 0..<100 { #expect(try parser.take(65) == nil) }
        #expect(throws: EventParser.TooLong.self) { try parser.take(65) }
        // Many short lines of one event count together.
        var lines = EventParser(limit: 100)
        #expect(throws: EventParser.TooLong.self) {
            for byte in String(repeating: "data: 1234\n", count: 40).utf8 { _ = try lines.take(byte) }
        }
    }
}

/// What a stream says until it is over. The waits take no time here, so a stream
/// that never gives up would fill the memory: 50 are enough for every test.
private func all(_ stream: StreamNewsSequence) async -> [StreamNews] {
    var all: [StreamNews] = []
    for await one in stream {
        all.append(one)
        if all.count == 50 { break }
    }
    return all
}

@Suite(.timeLimit(.minutes(1))) struct StreamTests {
    typealias Connection = FakeStreams.Connection
    let clock = Clock()

    /// Everything until the stream is over, with waits that take no time.
    func news(_ web: FakeStreams, after: Int? = nil, logins: MemoryLogins = MemoryLogins(login("old"))) async
        -> [StreamNews]
    {
        let client = PebbleClient(
            address: home, store: logins, transport: web, now: { [clock] in clock.now }, sleep: { _ in })
        return await all(client.events(["v1", "events"], after: after))
    }
    let end = StreamNews.ended(.refused(status: 418, message: ""))
    let lost = StreamNews.lost(.unreachable(.networkConnectionLost))

    @Test func goesOnBehindTheLastEvent() async throws {
        let web = FakeStreams([
            Connection(lines: [.text("id: 4\ndata: a\n\n"), .text("data: b\n\n"), .text("id: 5\ndata: cut")]),
            Connection(lines: [.fail(.timedOut)]),
            Connection(lines: [.text("id: 5\ndata: c\n\n")]),
        ])
        #expect(
            await news(web) == [
                .connected, .event(event("a", id: 4)), .event(event("b")), lost, .lost(.unreachable(.timedOut)),
                .connected, .event(event("c", id: 5)), lost, end,
            ])
        #expect(await web.resumed == [nil, "4", "4", "5"])
        let first = try #require(await web.asked.first)
        #expect(first.value(forHTTPHeaderField: "Authorization") == "Bearer \(login("old").token)")
        #expect(first.timeoutInterval == 20)
    }

    @Test func beginsAtTheCursorOfTheHistoryAlsoAtZero() async {
        let web = FakeStreams([])
        #expect(await news(web, after: 0) == [end])
        #expect(await web.resumed == ["0"])
    }

    @Test func aSignOfLifeMeansConnected() async {
        #expect(await news(FakeStreams([Connection(lines: [.text(": ping\r\n\r\n")])])) == [.connected, lost, end])
    }

    /// The console answers 200, and the refusal is in the stream.
    @Test(arguments: [404, 403])
    func aRefusalBehindTheConsoleEndsIt(_ status: Int) async {
        let web = FakeStreams([
            Connection(lines: [.text("event: error\ndata: Upstream returned status \(status)\n\n")]), Connection(),
        ])
        #expect(await news(web) == [.ended(.refused(status: status, message: ""))])
    }

    @Test func aNodeInTroubleIsTriedAgain() async {
        let web = FakeStreams([
            Connection(lines: [.text("event: error\ndata: Upstream returned status 502\n\n")]), Connection(status: 503),
        ])
        #expect(
            await news(web) == [
                .lost(.refused(status: 502, message: "")), .lost(.refused(status: 503, message: "")), end,
            ])
    }

    @Test func aWebPageIsNoStream() async {
        let web = FakeStreams([Connection(type: "text/html", lines: [.text("data: x\n\n")])])
        #expect(await news(web) == [.ended(.notPebble)])
    }

    @Test func aRefusedLoginEndsIt() async {
        let logins = MemoryLogins(login("old"))
        #expect(await news(FakeStreams([Connection(status: 401)]), logins: logins) == [.ended(.signedOut)])
        #expect(logins.kept.isEmpty)
        let web = FakeStreams([])
        #expect(await news(web, logins: MemoryLogins()) == [.ended(.signedOut)])
        #expect(await web.asked.isEmpty)
    }

    @Test func aLockedDeviceIsWaitedFor() async {
        let logins = MemoryLogins(login("old"))
        logins.state.withLock { $0.isLocked = true }
        let client = PebbleClient(
            address: home, store: logins, transport: FakeStreams([]), now: { start },
            sleep: { _ in logins.state.withLock { $0.isLocked = false } })
        let got = await all(client.events(["x"]))
        #expect(got == [.lost(.loginLocked), end])
    }

    @Test func goesOnWithTheLoginAnExtensionRenewed() async throws {
        let logins = MemoryLogins(login("old"))
        let web = FakeStreams([Connection(status: 401)])
        let client = PebbleClient(address: home, store: logins, transport: web, now: { start }, sleep: { _ in })
        #expect(await client.login == login("old"))
        try logins.save(login("other"), for: home)
        #expect(await all(client.events(["x"])) == [lost, end])
        #expect(await web.asked.last?.value(forHTTPHeaderField: "Authorization")?.hasSuffix(".other") == true)
    }

    @Test func theDeviceSocketGetsTheLogin() async throws {
        let web = FakeWeb { _ in throw URLError(.timedOut) }
        let client = PebbleClient(address: home, store: MemoryLogins(login("old")), transport: web, now: { start })
        let request = try await client.deviceRequest()
        #expect(request.url?.absoluteString == "wss://pebble.example/v1/api/devices/connect")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(login("old").token)")
        #expect(request.value(forHTTPHeaderField: "Origin") == nil && !request.httpShouldHandleCookies)
        try await client.signOut()
        await #expect(throws: PebbleError.signedOut) { try await client.deviceRequest() }
    }

    /// The next person at this Mac must not see what still comes.
    @Test func nothingComesAfterSigningOut() async throws {
        let (reached, open) = (AsyncStream.makeStream(of: Void.self), AsyncStream.makeStream(of: Void.self))
        let web = FakeStreams([
            Connection(lines: [
                .text("data: a\n\n"),
                .wait {
                    reached.continuation.finish()
                    for await _ in open.stream {}
                }, .text("data: private\n\n"),
            ])
        ])
        let client = PebbleClient(
            address: home, store: MemoryLogins(login("old")), transport: web, now: { start }, sleep: { _ in })
        let got = Task { await all(client.events(["x"])) }
        for await _ in reached.stream {}
        try await client.signOut()
        open.continuation.finish()
        #expect(await got.value.last == .ended(.signedOut))
        #expect(await !got.value.contains(.event(event("private"))))
    }

    @Test func aStreamNeverGoesOnAsSomebodyElse() async throws {
        let gate = Gate()
        let robin = "{\"jwt\":\"\(token("robins"))\",\"user_id\":\"robin\"}"
        let web = FakeStreams([Connection(lines: [.text("data: a\n\n"), .fail(.timedOut)])], answer: robin)
        let client = PebbleClient(
            address: home, store: MemoryLogins(login("old")), transport: web, now: { start },
            sleep: { _ in await gate.wait() })
        let got = Task { await all(client.events(["x"])) }
        await gate.isReached()
        try await client.signOut()
        try await client.signIn(username: "robin", password: "x")
        gate.open()
        #expect(await got.value.last == .ended(.signedOut))
        #expect(await web.asked.count == 1)
    }

    @Test func stopsWhenNobodyListens() async {
        let stopped = AsyncStream.makeStream(of: Void.self)
        let web = FakeStreams([Connection(lines: [.fail(.timedOut)])])
        let client = PebbleClient(
            address: home, store: MemoryLogins(login("old")), transport: web, now: { start },
            sleep: { _ in
                defer { stopped.continuation.finish() }
                try await Task.sleep(for: .seconds(600))
            })
        for await one in client.events(["x"]) where one != .connected { break }
        for await _ in stopped.stream {}
        #expect(await web.asked.count == 1)
    }

    @Test func waitsLongerEachTimeAndLessAfterAGoodConnection() async {
        let waited = OSAllocatedUnfairLock(initialState: [Duration]())
        let gate = Gate()
        let bad = Connection(lines: [.fail(.timedOut)])
        // However long pebble says nothing, that is no good connection.
        let silent = Connection(lines: [.wait { [clock] in clock.pass(20) }, .fail(.timedOut)])
        let good = Connection(lines: [
            .text(": ping\n\n"),
            .wait { [clock] in
                await gate.wait()
                clock.pass(10)
            }, .fail(.timedOut),
        ])
        let client = PebbleClient(
            address: home, store: MemoryLogins(login("old")), transport: FakeStreams([bad, bad, silent, good, bad]),
            now: { [clock] in clock.now }, sleep: { time in waited.withLock { $0.append(time) } })
        for await one in client.events(["x"]).prefix(50) where one == .connected { gate.open() }
        let seconds = waited.withLock { $0.map { $0 / .seconds(1) } }
        #expect(seconds.count == 5)
        for (got, meant) in zip(seconds, [1.0, 2, 4, 1, 2]) { #expect((meant * 0.8...meant * 1.2).contains(got)) }
        var waits = Waits()
        for _ in 0..<20 { _ = waits.delay() }
        #expect(waits.delay(spread: 1) == .seconds(30))
    }

    @Test func aLongStreamRenewsTheLoginButNotWithEveryLine() async {
        let web = FakeWeb { _ in throw URLError(.timedOut) }
        let client = PebbleClient(
            address: home, store: MemoryLogins(login("old")), transport: web, now: { [clock] in clock.now })
        clock.pass(4000)
        for _ in 0..<5 { await client.renewIfOld() }
        #expect(await web.asked.count == 1)
        clock.pass(61)
        await client.renewIfOld()
        #expect(await web.asked.count == 2)
    }

    /// The real network code: pieces come before the answer is complete, and silence ends it.
    @Test func overTheNetwork() async throws {
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n"
        let server = try await LocalServer(head + "id: 1\r\ndata: a\r\n\r\n", stays: true)
        defer { server.stop() }
        var request = URLRequest(url: server.address.url)
        request.timeoutInterval = 0.5
        let (pieces, response) = try await WebTransport().open(request)
        #expect(response.statusCode == 200 && response.mimeType == "text/event-stream")
        var parser = EventParser()
        var found: [ServerEvent] = []
        await #expect(throws: URLError.self) {
            for try await piece in pieces {
                for byte in piece { if let one = try parser.take(byte) { found.append(one) } }
            }
        }
        #expect(found == [event("a", id: 1)])
    }

    /// The limit is of no use if the line is collected before the parser sees it.
    @Test func aLineWithoutEndIsStoppedOverTheNetwork() async throws {
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n"
        let server = try await LocalServer(head + "data: " + String(repeating: "x", count: 1 << 20))
        defer { server.stop() }
        let (pieces, _) = try await WebTransport().open(URLRequest(url: server.address.url))
        var parser = EventParser(limit: 200_000)
        await #expect(throws: EventParser.TooLong.self) {
            for try await piece in pieces {
                #expect(piece.count <= WebTransport.longestPiece)
                for byte in piece { _ = try parser.take(byte) }
            }
        }
    }

    /// Not only the reading stops: pebble must not go on sending to nobody.
    @Test func theConnectionIsClosedWhenNobodyListens() async throws {
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n"
        let server = try await LocalServer(head + "data: a\n\n", stays: true)
        defer { server.stop() }
        var request = URLRequest(url: server.address.url)
        // Far beyond the time limit, so that silence is not what closes it.
        request.timeoutInterval = 600
        let transport = WebTransport()
        let (pieces, _) = try await transport.open(request)
        let gate = Gate()
        let reading = Task {
            for try await _ in pieces { gate.open() }
        }
        await gate.wait()
        reading.cancel()
        await server.isClosed()
        #expect(!Task.isCancelled)
    }

    /// For example after a refusal: the reader goes on with something else.
    @Test func theConnectionIsClosedWhenTheAnswerIsDropped() async throws {
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n"
        let server = try await LocalServer(head + "data: a\n\n", stays: true)
        defer { server.stop() }
        var request = URLRequest(url: server.address.url)
        request.timeoutInterval = 600
        let transport = WebTransport()
        func readOne() async throws {
            for try await _ in try await transport.open(request).0 { return }
        }
        try await readOne()
        await server.isClosed()
        #expect(!Task.isCancelled)
    }

    /// Pebble may send faster than somebody reads. What is on its way must stay small.
    @Test func aSlowReaderHoldsUpTheStream() async {
        let given = OSAllocatedUnfairLock(initialState: 0)
        let handover = Handover<Int>(room: 4)
        let giving = Task {
            for number in 1...1000 {
                await handover.give(number)
                given.withLock { $0 = number }
            }
            handover.end()
        }
        var got: [Int] = []
        while let one = await handover.take() {
            got.append(one)
            await Task.yield()
            #expect(given.withLock { $0 } <= one + 4)
        }
        await giving.value
        #expect(got == Array(1...1000))
    }

    @Test func nobodyWaitsForAReaderWhoLeft() async {
        let handover = Handover<Int>(room: 1)
        let giving = Task { for number in 1...3 { await handover.give(number) } }
        #expect(await handover.take() == 1)
        handover.end(dropping: true)
        await giving.value
        #expect(await handover.take() == nil)
    }
}
