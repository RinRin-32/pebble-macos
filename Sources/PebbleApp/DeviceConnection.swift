import Foundation
import Observation
import PebbleKit
import PebbleProtocol

/// The WebSocket of docs/PROTOCOL.md. It sends the login cookie of the pebble
/// window, and only to the configured pebble.
@MainActor @Observable
final class DeviceConnection {
    static let cookieName = "turnstone_auth_console"

    enum State: Equatable {
        case signedOut, connecting, connected
        /// Connects again by itself.
        case waiting(String)
        /// Stays closed until the person asks for it.
        case closed(String)
    }

    private(set) var state: State = .signedOut
    /// Pebble said the login is over: read the cookie again.
    @ObservationIgnored var loginEnded: () -> Void = {}

    @ObservationIgnored private let computer: ComputerUse
    @ObservationIgnored private let deviceID: String
    @ObservationIgnored private let name: String
    @ObservationIgnored private let appVersion: String
    @ObservationIgnored private var status: DeviceStatus
    @ObservationIgnored private let pingEvery: Duration
    @ObservationIgnored private var address: PebbleAddress?
    @ObservationIgnored private var cookie: String?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    /// A connection that lasted this long was a good one.
    @ObservationIgnored private let goodAfter: Duration
    @ObservationIgnored private(set) var backoff = Backoff()

    init(
        computer: ComputerUse, deviceID: String, name: String, appVersion: String,
        status: DeviceStatus, pingEvery: Duration = .seconds(30),
        goodAfter: Duration = .seconds(60)
    ) {
        self.computer = computer
        self.deviceID = deviceID
        self.name = name
        self.appVersion = appVersion
        self.status = status
        self.pingEvery = pingEvery
        self.goodAfter = goodAfter
        computer.send = { [weak self] frame in self?.send(frame) }
    }

    /// Call when the address or the login may have changed.
    func update(address: PebbleAddress?, cookie: String?) {
        let sameUser = Self.user(of: cookie) == Self.user(of: self.cookie)
        let changed = address != self.address || cookie != self.cookie
        let mustRestart = address != self.address || cookie == nil || !sameUser
        self.address = address
        self.cookie = cookie
        guard changed else { return }
        // Pebble renews the cookie now and then: a live connection stays.
        switch state {
        case .connected, .closed: if mustRestart { reconnect() }
        default: reconnect()
        }
    }

    /// After sleep the old connection is most likely dead.
    func wake() {
        if case .closed = state { return }
        reconnect()
    }

    /// Connect now.
    func reconnect() {
        loop?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        backoff.reset()
        guard address != nil, cookie != nil else {
            loop = nil
            state = .signedOut
            return
        }
        let previous = loop
        state = .connecting
        loop = Task { [weak self] in
            await previous?.value
            await self?.run()
        }
    }

    func update(status: DeviceStatus) {
        guard status != self.status else { return }
        self.status = status
        send(.status(status))
    }

    private func run() async {
        while !Task.isCancelled {
            guard let address, let cookie else { return }
            state = .connecting
            let ended = await connectOnce(address, cookie)
            if Task.isCancelled { return }
            state = ended
            guard case .waiting = ended else { return }
            try? await Task.sleep(for: backoff.delay())
        }
    }

    /// Returns when the connection is over, with the state that follows.
    private func connectOnce(_ address: PebbleAddress, _ cookie: String) async -> State {
        var request = URLRequest(url: address.deviceSocket)
        request.setValue("\(Self.cookieName)=\(cookie)", forHTTPHeaderField: "Cookie")
        // No `Origin` header: that is how pebble tells this app from a web page.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = maxIncomingFrameBytes
        self.socket = socket
        defer {
            socket.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
            if self.socket === socket { self.socket = nil }
            computer.disconnected()
        }
        socket.resume()
        write(
            .hello(platform: .macos, deviceID: deviceID, name: name, appVersion: appVersion, status: status), to: socket
        )
        let sentStatus = status

        let welcomeTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled, self?.state == .connecting { socket.cancel() }
        }
        var pings: Task<Void, Never>?
        var connectedAt: ContinuousClock.Instant?
        defer {
            welcomeTimer.cancel()
            pings?.cancel()
            if let connectedAt, connectedAt.duration(to: .now) >= goodAfter { backoff.reset() }
        }

        do {
            while true {
                guard case .string(let text) = try await socket.receive() else { continue }
                try Task.checkCancellation()
                let frame = await PebbleFrame.read(text)
                try Task.checkCancellation()
                if case .welcome(let version) = frame {
                    guard version == protocolVersion else {
                        return .closed("Pebble and this app need the same version. Update them.")
                    }
                    guard state != .connected else { continue }
                    state = .connected
                    connectedAt = .now
                    pings = Task { [pingEvery] in await Self.ping(socket, every: pingEvery) }
                    if status != sentStatus { write(.status(status), to: socket) }
                } else if state == .connected {
                    handle(frame)
                }
            }
        } catch {
            return ended(socket)
        }
    }

    private func ended(_ socket: URLSessionWebSocketTask) -> State {
        switch CloseCode(rawValue: socket.closeCode.rawValue) {
        case .replaced: return .closed("Another copy of this app is connected.")
        case .disconnected: return .closed("Disconnected in pebble.")
        case .tooManyDevices: return .closed("Too many devices are connected to pebble.")
        case .loginEnded:
            loginEnded()
            return .waiting("The login ended.")
        case nil: break
        }
        switch (socket.response as? HTTPURLResponse)?.statusCode {
        case 401, 403: return .waiting("Pebble did not accept the login.")
        case 404: return .waiting("This pebble does not support devices yet.")
        default: return .waiting("No connection to pebble.")
        }
    }

    private func handle(_ frame: PebbleFrame) {
        switch frame {
        case .request(let request): computer.receive(request)
        case .cancel(let id): computer.cancel(id)
        case .unknown(let id?):
            send(.result(id: id, .failure(DeviceError(.unsupported, "This app does not know that request."))))
        case .unknown, .welcome: break
        }
    }

    private func send(_ frame: AppFrame) {
        guard state == .connected, let socket else { return }
        write(frame, to: socket)
    }

    /// Not `async`, so frames keep their order.
    private func write(_ frame: AppFrame, to socket: URLSessionWebSocketTask) {
        guard var text = try? frame.encoded() else { return }
        if text.utf8.count > maxFrameBytes, case .result(let id, _) = frame {
            // Pebble would close the connection over it.
            let error = DeviceError(.failed, "The answer is too large.")
            guard let short = try? AppFrame.result(id: id, .failure(error)).encoded() else { return }
            text = short
        }
        socket.send(.string(text)) { error in
            if error != nil { socket.cancel() }
        }
    }

    /// Closes the socket when a ping stays unanswered.
    private nonisolated static func ping(_ socket: URLSessionWebSocketTask, every interval: Duration) async {
        let answered = Flag()
        while !Task.isCancelled {
            await answered.set(false)
            socket.sendPing { error in
                if error == nil { Task { await answered.set(true) } }
            }
            try? await Task.sleep(for: interval)
            if Task.isCancelled { return }
            if await !answered.value {
                socket.cancel()
                return
            }
        }
    }

    /// The user in the login token, to notice that someone else logged in.
    /// Pebble checks the token; this only compares. Unreadable: the token itself.
    static func user(of cookie: String?) -> String? {
        guard let cookie else { return nil }
        let parts = cookie.split(separator: ".")
        guard parts.count == 3 else { return cookie }
        var body = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        body += String(repeating: "=", count: (4 - body.count % 4) % 4)
        guard let data = Data(base64Encoded: body),
            let user = (try? JSONDecoder().decode(JSONValue.self, from: data))?["sub"]?.string
        else { return cookie }
        return user
    }
}

private actor Flag {
    private(set) var value = false
    func set(_ value: Bool) { self.value = value }
}

/// A redirect would carry the cookie to another place.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}
