import Foundation
import PebbleProtocol

public enum PebbleError: Error, Equatable {
    /// Nobody is logged in, or the login has ended.
    case signedOut
    case wrongPassword
    /// Pebble takes no more tries for this many seconds.
    case tooManyTries(seconds: Int?)
    /// This pebble has no login with a password.
    case passwordOff
    /// Pebble said no, in its own words.
    case refused(status: Int, message: String)
    /// Whatever answers there does not talk like pebble.
    case notPebble
    case unreachable(URLError.Code)
    /// The one who asked does not want the answer any more.
    case cancelled
    /// Nobody can tell yet who is logged in: the device is locked. Try again later.
    case loginLocked
    /// Logged out here, but the Keychain would not remove the login.
    case loginNotRemoved
}

extension PebbleError {
    /// Pebble may have done what was asked, although no good answer came. Then
    /// look before sending a message again, or it is there twice.
    public var mayHaveArrived: Bool {
        switch self {
        case .unreachable(let code): !Self.beforeSending.contains(code)
        // 503 is pebble's own "nothing can take this".
        case .refused(let status, _): status >= 500 && status != 503
        case .cancelled, .notPebble: true
        default: false
        }
    }

    init(network error: any Error) {
        let code = (error as? URLError)?.code
        self = error is CancellationError || code == .cancelled ? .cancelled : .unreachable(code ?? .unknown)
    }

    private static let beforeSending: Set<URLError.Code> = [
        .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive, .cannotFindHost,
        .dnsLookupFailed, .cannotConnectToHost, .secureConnectionFailed, .serverCertificateUntrusted,
        .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot,
    ]
}

/// How one can log in to this pebble.
public struct SignInOptions: Equatable, Sendable {
    public let password: Bool
    /// The name for the button, if there is a single sign-on.
    public let singleSignOn: String?
    /// A new pebble without anybody in it. That is set up on the web page.
    public let needsSetup: Bool
}

/// One pebble and the person logged in to it. The login goes only to its address.
/// For another address, sign out here first and then make a new client: what
/// this one still hears after that is dropped.
public actor PebbleClient {
    public nonisolated let address: PebbleAddress
    private let store: any LoginStore
    let transport: any Transport
    let now: @Sendable () -> Date
    let sleep: @Sendable (Duration) async throws -> Void
    private var known: Login? {
        didSet { if known?.userID != oldValue?.userID { person += 1 } }
    }
    private var isRead = false
    /// What the store has, as far as this client knows.
    private var stored: Login?
    /// Goes up when somebody else, or nobody, is logged in. What was asked before
    /// belongs to the one before.
    private(set) var person = 0
    /// Goes up with each signing in and out. Only the last one counts.
    private var attempt = 0
    private var renewal: Task<Void, Never>?
    private var lastRenewal = Date.distantPast

    /// Starts with the login kept for this address.
    public init(
        address: PebbleAddress, store: any LoginStore, transport: any Transport = WebTransport(),
        now: @escaping @Sendable () -> Date = { .now },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.address = address
        self.store = store
        self.transport = transport
        self.now = now
        self.sleep = sleep
    }

    /// Nil if nobody is logged in, and also while `isLocked`.
    public var login: Login? {
        if !isRead {
            do {
                stored = try store.login(for: address)
                isRead = true
            } catch {
                // What can never be read counts as none.
                isRead = !(error is LoginLocked)
            }
            known = stored.flatMap { $0.expires > now() ? $0 : nil }
        }
        return known
    }

    /// The login cannot be read yet, so `login` says nothing. An iPhone can start
    /// an app before it is unlocked.
    public var isLocked: Bool { login == nil && !isRead }

    /// The login as pebble's own page keeps it, for a web view of the app. Like
    /// pebble's cookie, scripts cannot read it, and it goes only to this address.
    public func cookie(named name: String) -> HTTPCookie? {
        guard let login, let host = address.url.host() else { return nil }
        var parts: [HTTPCookiePropertyKey: Any] = [
            .name: name, .value: login.token, .domain: host, .path: "/", .expires: login.expires,
            .sameSitePolicy: HTTPCookieStringPolicy.sameSiteLax, HTTPCookiePropertyKey("HttpOnly"): "TRUE",
        ]
        if address.url.scheme == "https" { parts[.secure] = "TRUE" }
        return HTTPCookie(properties: parts)
    }

    // MARK: Logging in and out

    public func signInOptions() async throws(PebbleError) -> SignInOptions {
        struct Answer: Decodable {
            let setupRequired: Bool
            let oidcEnabled, passwordEnabled: Bool?
            let oidcProviderName: String?
        }
        let (data, response) = try await send(try request("GET", ["v1", "api", "auth", "status"]))
        let answer: Answer = try read(try checked(data, response))
        return SignInOptions(
            password: answer.passwordEnabled ?? true,
            singleSignOn: answer.oidcEnabled == true ? answer.oidcProviderName ?? "SSO" : nil,
            needsSetup: answer.setupRequired)
    }

    /// Never tried again by itself: pebble counts wrong passwords.
    public func signIn(username: String, password: String) async throws(PebbleError) {
        var request = try request("POST", ["v1", "api", "auth", "login"])
        request.setJSON(["username": username, "password": password])
        attempt += 1
        let mine = attempt
        let (data, response) = try await send(request)
        // Signed out meanwhile, or in with something else.
        guard attempt == mine else { throw .cancelled }
        switch response.statusCode {
        case 401: throw .wrongPassword
        case 403: throw .passwordOff
        case 429: throw .tooManyTries(seconds: response.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) })
        default: keep(try newLogin(in: try checked(data, response)))
        }
    }

    /// Forgets the login first, so it is gone even if pebble does not answer.
    public func signOut() async throws(PebbleError) {
        let old = login
        attempt += 1
        (known, stored, isRead) = (nil, nil, true)
        let removed = (try? store.removeAll()) != nil
        if let old, var request = try? request("POST", ["v1", "api", "auth", "logout"]) {
            request.setLogin(old)
            _ = try? await send(request)
        }
        if !removed { throw .loginNotRemoved }
    }

    // MARK: Requests

    /// Sends a request with the login and gives the answer's body. Each part of
    /// `path` is one step.
    ///
    /// With `userID` it goes out only in the name of this person.
    ///
    /// Approvals do not go this way, only through `LiveChat` and its rules.
    public func data(
        _ path: [String], method: String = "GET", query: [String: String] = [:],
        json: (any Encodable & Sendable)? = nil, as userID: String? = nil
    ) async throws(PebbleError) -> Data {
        let isApproving = path.contains { Self.approving.contains($0.lowercased()) }
        // A new chat that would never ask.
        let fields = json.flatMap { try? JSONEncoder.pebble.encode($0) }.flatMap { JSONValue($0) }
        guard method == "GET" || (!isApproving && fields?["auto_approve"] == nil) else {
            throw .refused(status: 0, message: "Approvals need a card.")
        }
        return try await fetch(path, method: method, query: query, json: json, as: userID)
    }

    /// Everything of pebble that answers a card, or makes it ask less.
    private static let approving: Set = ["approve", "approval-mode", "approval-default", "full-access", "trust"]

    func fetch(
        _ path: [String], method: String = "GET", query: [String: String] = [:],
        json: (any Encodable & Sendable)? = nil, form: FileForm? = nil, as userID: String? = nil
    ) async throws(PebbleError) -> Data {
        var request = try request(method, path, query: query)
        if let json { request.setJSON(json) }
        if let form {
            request.setValue("multipart/form-data; boundary=\(form.boundary)", forHTTPHeaderField: "Content-Type")
            request.httpBody = form.body
        }
        _ = try currentLogin()
        let mine = person
        await renewIfOld()
        // Once more if the login was renewed meanwhile. Never as somebody else.
        for _ in 0..<2 {
            guard person == mine, let used = login, used.userID == userID ?? used.userID else { throw .signedOut }
            request.setLogin(used)
            let (data, response) = try await send(request)
            if response.statusCode == 401 {
                refused(used)
                continue
            }
            // Nobody is there for the answer any more.
            guard person == mine else { throw .cancelled }
            return try checked(data, response)
        }
        throw .signedOut
    }

    /// The same, read as JSON. `userId` stands for pebble's `user_id`.
    public func json<Answer: Decodable & Sendable>(
        _ path: [String], method: String = "GET", query: [String: String] = [:],
        json: (any Encodable & Sendable)? = nil, as userID: String? = nil
    ) async throws(PebbleError) -> Answer {
        try read(try await data(path, method: method, query: query, json: json, as: userID))
    }

    /// What the person is called. Nil: pebble does not say.
    public func personName() async throws(PebbleError) -> String? {
        let answer: JSONValue = try await json(["v1", "api", "auth", "whoami"])
        return answer["username"]?.string
    }

    /// For the device connection, a WebSocket: the request that opens it, with
    /// the login in it. For this address only, so do not keep it.
    public func deviceRequest() async throws(PebbleError) -> URLRequest {
        _ = try currentLogin()
        let mine = person
        await renewIfOld()
        guard person == mine else { throw .signedOut }
        var request = URLRequest(url: address.deviceSocket)
        request.httpShouldHandleCookies = false
        request.setLogin(try currentLogin())
        return request
    }

    // MARK: The login

    func currentLogin() throws(PebbleError) -> Login {
        guard let login else { throw isLocked ? .loginLocked : .signedOut }
        return login
    }

    /// A login lasts a day from its last renewal. So it is renewed after an hour
    /// of use, not shortly before it ends.
    func renewIfOld() async {
        startRenewal()
        await renewal?.value
    }

    func startRenewal() {
        // `abs`: also when the clock was set back.
        guard renewal == nil, let old = login, abs(now().timeIntervalSince(old.received)) > 3600 else { return }
        // One that failed is tried again after a minute, not with every line of a stream.
        guard abs(now().timeIntervalSince(lastRenewal)) > 60 else { return }
        lastRenewal = now()
        renewal = Task {
            await renew(old)
            renewal = nil
        }
    }

    private func renew(_ old: Login) async {
        guard var request = try? request("POST", ["v1", "api", "auth", "refresh"]) else { return }
        request.setLogin(old)
        guard let (data, response) = try? await send(request) else { return }
        // Logged out, or in as somebody else, while pebble was thinking.
        guard known == old else { return }
        if [401, 403].contains(response.statusCode) { return refused(old) }
        guard response.statusCode == 200, let new = try? newLogin(in: data), new.userID == old.userID else { return }
        // Without the store the login lasts until the app quits.
        guard stored != nil else {
            known = new
            return
        }
        do {
            let there = try store.login(for: address)
            if there == stored, try store.update(new, for: address) {
                (known, stored) = (new, new)
            } else {
                changedElsewhere(there)
            }
        } catch {
            // Locked just now. The old one is still there.
            known = new
        }
    }

    /// After signing in.
    private func keep(_ new: Login) {
        (known, isRead) = (new, true)
        do {
            try store.save(new, for: address)
            stored = new
            try store.removeAll(except: address)
        } catch {
            // Rather none than that of somebody else.
            if stored != new {
                stored = nil
                try? store.removeAll()
            }
        }
    }

    /// Pebble does not take this login any more.
    func refused(_ used: Login) {
        guard known == used else { return }
        do {
            let there = try store.login(for: address)
            guard there == stored else { return changedElsewhere(there) }
            if there != nil { try store.removeAll() }
        } catch {
            // It stays behind, and pebble refuses it again.
        }
        (known, stored) = (nil, nil)
    }

    /// An extension of the app has the same entry: it renewed the login, or the
    /// app has logged out, or somebody else in.
    private func changedElsewhere(_ there: Login?) {
        if there?.userID != known?.userID { known = nil }
        stored = there
        known = there.flatMap { $0.expires > now() ? $0 : nil }
    }

    private func newLogin(in data: Data) throws(PebbleError) -> Login {
        struct Answer: Decodable {
            let jwt, userId: String
            let permissions: String?
        }
        guard let answer = try? JSONDecoder.pebble.decode(Answer.self, from: data),
            let login = Login(
                token: answer.jwt, userID: answer.userId, permissions: answer.permissions, received: now())
        else { throw .notPebble }
        return login
    }

    // MARK: Sending

    func request(
        _ method: String, _ path: [String], query: [String: String] = [:]
    ) throws(PebbleError) -> URLRequest {
        guard let url = address.url(path, query: query) else {
            throw .refused(status: 0, message: "This address cannot be used.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        return request
    }

    private func send(_ request: URLRequest) async throws(PebbleError) -> (Data, HTTPURLResponse) {
        do { return try await transport.send(request) } catch {
            throw PebbleError(network: error)
        }
    }

    func checked(_ data: Data, _ response: HTTPURLResponse) throws(PebbleError) -> Data {
        switch response.statusCode {
        case 200..<300: return data
        case 300..<400: throw .notPebble
        default:
            struct Answer: Decodable { let error: String }
            let message = (try? JSONDecoder.pebble.decode(Answer.self, from: data))?.error
            throw .refused(status: response.statusCode, message: String((message ?? "").prefix(500)))
        }
    }

    private func read<Answer: Decodable>(_ data: Data) throws(PebbleError) -> Answer {
        guard let answer = try? JSONDecoder.pebble.decode(Answer.self, from: data) else { throw .notPebble }
        return answer
    }
}

/// Pebble writes `user_id`, Swift `userId`. Keys of dictionaries stay as they are.
extension JSONDecoder {
    static var pebble: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}

extension JSONEncoder {
    static var pebble: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }
}

extension URLRequest {
    mutating func setLogin(_ login: Login) {
        setValue("Bearer \(login.token)", forHTTPHeaderField: "Authorization")
    }

    fileprivate mutating func setJSON(_ value: any Encodable) {
        setValue("application/json", forHTTPHeaderField: "Content-Type")
        httpBody = try? JSONEncoder.pebble.encode(value)
    }
}
