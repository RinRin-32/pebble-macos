import Foundation
import Network
import PebbleKit
import PebbleProtocol
import os

@testable import PebbleApp

/// Stands in for `PebbleControl`: answers when told to.
final class FakeControl: DeviceControl {
    struct State {
        var settings: [ControlSettings] = []
        var handled: [DeviceRequest] = []
        var cancelled = 0
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    let slow: Bool
    let ask: AskAccess?

    init(slow: Bool = false, ask: AskAccess? = nil) {
        self.slow = slow
        self.ask = ask
    }

    var settings: ControlSettings? { state.withLock { $0.settings.last } }
    var handled: [String] { state.withLock { $0.handled.map { "\($0.session.id):\($0.action.rawValue)" } } }
    var cancelled: Int { state.withLock { $0.cancelled } }

    func update(_ settings: ControlSettings) { state.withLock { $0.settings.append(settings) } }

    func handle(_ request: DeviceRequest) async -> Result<JSONValue, DeviceError> {
        state.withLock { $0.handled.append(request) }
        if let ask, let app = request.params["app"]?.string {
            let answer = await ask(AppInfo(bundleID: app, name: "App"), request.session)
            return answer == .no ? .failure(DeviceError(.denied, "No.")) : .success(.string("\(answer)"))
        }
        if slow && request.action != .end {
            do { try await Task.sleep(for: .seconds(60)) } catch { state.withLock { $0.cancelled += 1 } }
        }
        return .success(.object(["echo": .string(request.id)]))
    }
}

/// A finger on the sensor, or not.
@MainActor final class FakeTouch: Authenticator {
    var isAvailable = true
    var answer = true
    var reasons: [String] = []
    /// Happens while macOS waits for the finger.
    var meanwhile: () async -> Void = {}

    func confirm(_ reason: String) async -> Bool {
        reasons.append(reason)
        await meanwhile()
        return answer
    }
}

/// Apps of example.com are installed, with small letters in their ids.
@MainActor func fakeInstalled(_ id: String) -> AppInfo? {
    id.lowercased().hasPrefix("com.example.") ? AppInfo(bundleID: id.lowercased(), name: "Installed") : nil
}

@MainActor func freshPreferences() -> Preferences {
    Preferences(store: MemoryDefaults())
}

/// Settings that leave no file behind.
final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    init() { super.init(suiteName: nil)! }
    required init?(coder: NSCoder) { nil }
    override func object(forKey key: String) -> Any? { values[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values[key] = nil }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
}

func request(
    _ id: String, chat: String = "c", _ action: Action = .observe, app: String? = nil, within: Duration = .seconds(30)
) -> DeviceRequest {
    DeviceRequest(
        id: id, session: ChatSession(id: chat, title: "Chat \(chat)"), action: action,
        params: .object(app.map { ["app": .string($0)] } ?? [:]), deadline: .now + within)
}

@MainActor func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<2000 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

/// A pebble with only the device WebSocket, on localhost.
final class FakePebble: Sendable {
    struct State {
        var received: [JSONValue] = []
        var headers: [[String: String]] = []
        var connection: NWConnection?
        var connections = 0
        var pings = 0
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake-pebble")
    private let welcome: String?
    private let answersPings: Bool

    init(welcome: String? = #"{"type":"welcome","protocol":1}"#, answersPings: Bool = true) async throws {
        self.welcome = welcome
        self.answersPings = answersPings
        let options = NWProtocolWebSocket.Options()
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        options.setClientRequestHandler(queue) { [state] _, headers in
            state.withLock {
                $0.headers.append(Dictionary(headers.map { ($0.name.lowercased(), $0.value) }) { a, _ in a })
            }
            return NWProtocolWebSocket.Response(
                status: .accept, subprotocol: nil, additionalHeaders: nil)
        }
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { done.resume() } }
            listener.start(queue: queue)
        }
    }

    deinit { listener.cancel() }

    var address: PebbleAddress { PebbleAddress("http://localhost:\(listener.port!.rawValue)")! }
    var received: [JSONValue] { state.withLock { $0.received } }
    var connections: Int { state.withLock { $0.connections } }
    var pings: Int { state.withLock { $0.pings } }
    func received(_ type: String) -> [JSONValue] { received.filter { $0["type"]?.string == type } }

    private func accept(_ connection: NWConnection) {
        state.withLock {
            $0.connection = connection
            $0.connections += 1
        }
        connection.start(queue: queue)
        read(connection)
    }

    private func read(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self, error == nil, let context else { return }
            let kind = context.protocolMetadata(definition: NWProtocolWebSocket.definition)
            if (kind as? NWProtocolWebSocket.Metadata)?.opcode == .ping {
                state.withLock { $0.pings += 1 }
                if answersPings { send(data ?? Data(), .init(opcode: .pong)) }
            } else if let data, let frame = try? JSONDecoder().decode(JSONValue.self, from: data) {
                state.withLock { $0.received.append(frame) }
                if frame["type"]?.string == "hello", let welcome { send(welcome) }
            } else {
                return
            }
            read(connection)
        }
    }

    func send(_ text: String) { send(Data(text.utf8), .init(opcode: .text)) }

    func close(_ code: CloseCode) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
        metadata.closeCode = .privateCode(UInt16(code.rawValue))
        send(Data(), metadata)
    }

    private func send(_ data: Data, _ metadata: NWProtocolWebSocket.Metadata) {
        let context = NWConnection.ContentContext(identifier: "frame", metadata: [metadata])
        state.withLock { $0.connection }?
            .send(content: data, contentContext: context, completion: .idempotent)
    }

    func drop() { state.withLock { $0.connection }?.forceCancel() }
}

/// Answers every connection with the same bytes.
final class FixedAnswer: Sendable {
    private let listener: NWListener
    let connections = OSAllocatedUnfairLock(initialState: 0)

    init(_ status: String, headers: String = "") async throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "fixed-answer")
        listener.newConnectionHandler = { [connections] connection in
            connections.withLock { $0 += 1 }
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                let answer = "HTTP/1.1 \(status)\r\n\(headers)Content-Length: 0\r\nConnection: close\r\n\r\n"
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

    deinit { listener.cancel() }

    var address: PebbleAddress { PebbleAddress("http://localhost:\(listener.port!.rawValue)")! }
}
