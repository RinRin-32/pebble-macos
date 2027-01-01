import Foundation
import Network
import os

@testable import PebbleKit

let home = PebbleAddress("https://pebble.example")!
let start = Date(timeIntervalSince1970: 1_800_000_000)

/// A token like pebble's. Only its times are read here.
func token(_ name: String, issued: Date = start, lasts: TimeInterval = 86_400) -> String {
    let body =
        "{\"iat\":\(issued.timeIntervalSince1970),\"exp\":\(issued.timeIntervalSince1970 + lasts),\"n\":\"\(name)\"}"
    let text = Data(body.utf8).base64EncodedString().replacing("+", with: "-").replacing("/", with: "_")
    return "head.\(text.replacing("=", with: "")).\(name)"
}

func login(_ name: String, issued: Date = start, user: String = "sam") -> Login {
    Login(token: token(name, issued: issued), userID: user, permissions: "read", received: issued)!
}

final class Clock: Sendable {
    private let time = OSAllocatedUnfairLock(initialState: start)
    var now: Date { time.withLock { $0 } }
    func pass(_ seconds: TimeInterval) { time.withLock { $0 += seconds } }
}

final class MemoryLogins: LoginStore {
    struct Broken: Error {}
    struct State {
        var kept: [String: Login] = [:]
        var isBroken = false
        var isLocked = false
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    init(_ login: Login? = nil) { state.withLock { $0.kept[home.originText] = login } }
    var kept: [String: Login] { state.withLock { $0.kept } }
    func login(for address: PebbleAddress) throws -> Login? {
        if state.withLock({ $0.isLocked }) { throw LoginLocked() }
        return kept[address.originText]
    }
    func save(_ login: Login, for address: PebbleAddress) throws {
        try state.withLock {
            if $0.isLocked { throw LoginLocked() }
            $0.kept[address.originText] = login
        }
    }
    func update(_ login: Login, for address: PebbleAddress) throws -> Bool {
        guard kept[address.originText] != nil else { return false }
        try save(login, for: address)
        return true
    }
    func removeAll(except address: PebbleAddress) throws {
        state.withLock { $0.kept = $0.kept.filter { $0.key == address.originText } }
    }
    func removeAll() throws {
        try state.withLock {
            if $0.isBroken { throw Broken() }
            $0.kept = [:]
        }
    }
}

/// Answers without a network, and remembers what was asked.
actor FakeWeb: Transport {
    typealias Answer = @Sendable (URLRequest) async throws -> (Int, String, [String: String])
    private(set) var asked: [URLRequest] = []
    private let answer: Answer
    init(_ answer: @escaping Answer) { self.answer = answer }

    var paths: [String] { asked.map { $0.url!.path() } }
    var logins: [String?] {
        asked.map { $0.value(forHTTPHeaderField: "Authorization")?.split(separator: ".").last.map(String.init) }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        asked.append(request)
        let (status, body, headers) = try await answer(request)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        return (Data(body.utf8), response)
    }

    func open(_ request: URLRequest) async throws -> (AsyncThrowingStream<Data, any Error>, HTTPURLResponse) {
        throw URLError(.unsupportedURL)
    }
}

/// Streams from a script: one entry per connection, then nothing more comes.
actor FakeStreams: Transport {
    enum Line: Sendable {
        case text(String)
        case fail(URLError.Code)
        case wait(@Sendable () async -> Void)
    }
    struct Connection: Sendable {
        var status = 200
        var type = "text/event-stream; charset=utf-8"
        var lines: [Line] = []
    }
    private var script: [Connection]
    private(set) var asked: [URLRequest] = []
    typealias Reply = @Sendable (URLRequest) async throws -> (Int, String)
    private let reply: Reply
    /// What was asked beside the streams: "POST send {…}".
    private(set) var told: [String] = []
    init(_ script: [Connection], answer: String = "{}") { (self.script, reply) = (script, { _ in (200, answer) }) }
    init(_ script: [Connection], reply: @escaping Reply) { (self.script, self.reply) = (script, reply) }

    /// Swift writes the fields in another order each time.
    private static func sorted(_ body: Data) -> Data {
        let json = try? JSONSerialization.jsonObject(with: body)
        return json.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) } ?? body
    }

    var resumed: [String?] { asked.map { $0.value(forHTTPHeaderField: "Last-Event-ID") } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let body = request.httpBody.map { " " + String(decoding: Self.sorted($0), as: UTF8.self) } ?? ""
        told.append("\(request.httpMethod!) \(request.url!.lastPathComponent)\(body)")
        let (status, text) = try await reply(request)
        return (
            Data(text.utf8),
            HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        )
    }

    func open(_ request: URLRequest) async throws -> (AsyncThrowingStream<Data, any Error>, HTTPURLResponse) {
        asked.append(request)
        let now = script.isEmpty ? Connection(status: 418) : script.removeFirst()
        let response = HTTPURLResponse(
            url: request.url!, statusCode: now.status, httpVersion: nil, headerFields: ["Content-Type": now.type])!
        let pieces = AsyncThrowingStream<Data, any Error> { pieces in
            Task {
                for line in now.lines {
                    switch line {
                    case .text(let text): pieces.yield(Data(text.utf8))
                    case .fail(let code): return pieces.finish(throwing: URLError(code))
                    case .wait(let until): await until()
                    }
                }
                pieces.finish()
            }
        }
        return (pieces, response)
    }
}

/// Holds an answer back until the test lets it go.
final class Gate: Sendable {
    private let reached = AsyncStream.makeStream(of: Void.self)
    private let opened = AsyncStream.makeStream(of: Void.self)
    func wait() async {
        reached.continuation.finish()
        for await _ in opened.stream {}
    }
    func isReached() async { for await _ in reached.stream {} }
    func open() { opened.continuation.finish() }
}

/// One answer for every request, on localhost. For what only the real network code does.
final class LocalServer: Sendable {
    private let listener: NWListener
    let requests = OSAllocatedUnfairLock(initialState: [String]())
    private let closed = AsyncStream.makeStream(of: Void.self)

    /// `stays`: the connection is left open after the answer, until the other side closes it.
    init(_ answer: String, stays: Bool = false) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "server")
        listener.newConnectionHandler = { [requests, closed] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                requests.withLock { $0.append(String(decoding: data ?? Data(), as: UTF8.self)) }
                if stays {
                    connection.send(content: Data(answer.utf8), completion: .idempotent)
                    // Nothing more is asked, so this returns when the connection is closed.
                    return connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in
                        closed.continuation.finish()
                        connection.cancel()
                    }
                }
                connection.send(
                    content: Data(answer.utf8), isComplete: true,
                    completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { done.resume() } }
            listener.start(queue: queue)
        }
    }
    var address: PebbleAddress { PebbleAddress("http://localhost:\(listener.port!.rawValue)")! }
    func stop() { listener.cancel() }
    /// Until the other side has closed a connection that stays.
    func isClosed() async { for await _ in closed.stream {} }
}
