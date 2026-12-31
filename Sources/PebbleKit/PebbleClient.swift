import Foundation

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
    /// Logged out here, but the Keychain would not remove the login.
    case loginNotRemoved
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
public actor PebbleClient {
    public nonisolated let address: PebbleAddress
    private let store: any LoginStore
    private let transport: any Transport
    private let now: @Sendable () -> Date
    public private(set) var login: Login?
    private var renewal: Task<Void, Never>?

    /// Starts with the login kept for this address. One that cannot be read
    /// counts as none.
    public init(
        address: PebbleAddress, store: any LoginStore, transport: any Transport = WebTransport(),
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.address = address
        self.store = store
        self.transport = transport
        self.now = now
        login = (try? store.login(for: address)).flatMap { $0.expires > now() ? $0 : nil }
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
        let (data, response) = try await send(request)
        switch response.statusCode {
        case 401: throw .wrongPassword
        case 403: throw .passwordOff
        case 429: throw .tooManyTries(seconds: response.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) })
        default: keep(try Self.login(in: try checked(data, response)))
        }
    }

    /// Forgets the login first, so it is gone even if pebble does not answer.
    public func signOut() async throws(PebbleError) {
        let old = login
        login = nil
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
    public func data(
        _ path: [String], method: String = "GET", query: [String: String] = [:],
        json: (any Encodable & Sendable)? = nil
    ) async throws(PebbleError) -> Data {
        var request = try request(method, path, query: query)
        if let json { request.setJSON(json) }
        await renewIfOld()
        // Once more if another login came in meanwhile.
        for _ in 0..<2 {
            guard let used = login else { throw .signedOut }
            request.setLogin(used)
            let (data, response) = try await send(request)
            if response.statusCode != 401 { return try checked(data, response) }
            if login == used { forget() }
        }
        throw .signedOut
    }

    /// The same, read as JSON. `userId` stands for pebble's `user_id`.
    public func json<Answer: Decodable & Sendable>(
        _ path: [String], method: String = "GET", query: [String: String] = [:],
        json: (any Encodable & Sendable)? = nil
    ) async throws(PebbleError) -> Answer {
        try read(try await data(path, method: method, query: query, json: json))
    }

    // MARK: The login

    /// A login lasts a day from its last renewal. So it is renewed after an hour
    /// of use, not shortly before it ends.
    private func renewIfOld() async {
        guard let old = login, now().timeIntervalSince(old.issued) > 3600 else { return }
        if renewal == nil {
            renewal = Task {
                await renew(old)
                renewal = nil
            }
        }
        await renewal?.value
    }

    private func renew(_ old: Login) async {
        guard var request = try? request("POST", ["v1", "api", "auth", "refresh"]) else { return }
        request.setLogin(old)
        guard let (data, response) = try? await send(request) else { return }
        // Logged out, or in as somebody else, while pebble was thinking.
        guard login == old else { return }
        if [401, 403].contains(response.statusCode) { return forget() }
        guard response.statusCode == 200, let new = try? Self.login(in: data), new.userID == old.userID else { return }
        keep(new)
    }

    /// Without the Keychain the login lasts until the app quits.
    private func keep(_ new: Login) {
        login = new
        try? store.removeAll()
        try? store.save(new, for: address)
    }

    /// Pebble does not take this login any more.
    private func forget() {
        login = nil
        try? store.removeAll()
    }

    private static func login(in data: Data) throws(PebbleError) -> Login {
        struct Answer: Decodable {
            let jwt, userId: String
            let permissions: String?
        }
        guard let answer = try? JSONDecoder.pebble.decode(Answer.self, from: data),
            let login = Login(token: answer.jwt, userID: answer.userId, permissions: answer.permissions)
        else { throw .notPebble }
        return login
    }

    // MARK: Sending

    private func request(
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
            throw .unreachable((error as? URLError)?.code ?? .unknown)
        }
    }

    private func checked(_ data: Data, _ response: HTTPURLResponse) throws(PebbleError) -> Data {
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
    fileprivate mutating func setLogin(_ login: Login) {
        setValue("Bearer \(login.token)", forHTTPHeaderField: "Authorization")
    }

    fileprivate mutating func setJSON(_ value: any Encodable) {
        setValue("application/json", forHTTPHeaderField: "Content-Type")
        httpBody = try? JSONEncoder.pebble.encode(value)
    }
}
