import Foundation
import Security
import Testing
import os

@testable import PebbleKit

private func answer(_ name: String, issued: Date = start, user: String = "sam") -> String {
    #"{"status":"ok","jwt":"\#(token(name, issued: issued))","user_id":"\#(user)","permissions":"read,write"}"#
}

@Suite(.timeLimit(.minutes(1))) struct LoginTests {
    @Test func signsInAndKeepsOnlyTheLogin() async throws {
        let (web, logins) = (FakeWeb { _ in (200, answer("new"), [:]) }, MemoryLogins())
        let client = PebbleClient(address: home, store: logins, transport: web, now: { start })
        #expect(await client.login == nil)
        try await client.signIn(username: "sam", password: "secret words")
        let request = try #require(await web.asked.first)
        #expect(
            request.url?.absoluteString == "https://pebble.example/v1/api/auth/login" && request.httpMethod == "POST")
        let body = try JSONDecoder().decode([String: String].self, from: try #require(request.httpBody))
        #expect(body == ["username": "sam", "password": "secret words"])
        let login = try #require(await client.login)
        #expect(login.userID == "sam" && login.permissions == ["read", "write"])
        #expect(login.expires == start + 86_400 && logins.kept == ["https://pebble.example": login])
        #expect(!String(decoding: try JSONEncoder().encode(login), as: UTF8.self).contains("secret"))
    }

    @Test(arguments: [
        (401, PebbleError.wrongPassword), (403, .passwordOff), (429, .tooManyTries(seconds: 120)), (302, .notPebble),
        (500, .refused(status: 500, message: "broken")),
    ])
    func aFailedSignInIsNotTriedAgain(_ status: Int, _ problem: PebbleError) async {
        let web = FakeWeb { _ in (status, #"{"error":"broken"}"#, ["Retry-After": "120"]) }
        let client = PebbleClient(address: home, store: MemoryLogins(), transport: web, now: { start })
        await #expect(throws: problem) { try await client.signIn(username: "sam", password: "x") }
        #expect(await web.asked.count == 1)
    }

    @Test(arguments: ["{}", "<html>", #"{"jwt":"a.b.c","user_id":"sam"}"#, #"{"jwt":"","user_id":"sam"}"#])
    func anAnswerWithoutALoginIsNotPebble(_ body: String) async {
        let client = PebbleClient(address: home, store: MemoryLogins(), transport: FakeWeb { _ in (200, body, [:]) })
        await #expect(throws: PebbleError.notPebble) { try await client.signIn(username: "sam", password: "x") }
        #expect(await client.login == nil)
    }

    @Test(arguments: [
        (#"{"auth_enabled":true,"has_users":true,"setup_required":false}"#, true, nil, false),
        (
            #"{"setup_required":false,"oidc_enabled":true,"oidc_provider_name":"Work","password_enabled":false}"#,
            false, "Work", false
        ),
        (#"{"setup_required":true}"#, true, nil, true),
    ])
    func waysToSignIn(_ body: String, password: Bool, singleSignOn: String?, setup: Bool) async throws {
        let web = FakeWeb { _ in (200, body, [:]) }
        let client = PebbleClient(address: home, store: MemoryLogins(login("old")), transport: web, now: { start })
        let expected = SignInOptions(password: password, singleSignOn: singleSignOn, needsSetup: setup)
        #expect(try await client.signInOptions() == expected)
        #expect(await web.logins == [nil])
    }

    @Test func signingOutForgetsAlsoWithoutAnAnswer() async throws {
        let (web, logins) = (FakeWeb { _ in throw URLError(.timedOut) }, MemoryLogins(login("old")))
        let client = PebbleClient(address: home, store: logins, transport: web, now: { start })
        try await client.signOut()
        #expect(await client.login == nil && logins.kept.isEmpty)
        #expect(await web.paths == ["/v1/api/auth/logout"])
    }

    /// Otherwise the person would be logged in again after the next start.
    @Test func saysWhenTheKeychainKeepsTheLogin() async {
        let logins = MemoryLogins(login("old"))
        logins.state.withLock { $0.isBroken = true }
        let client = PebbleClient(
            address: home, store: logins, transport: FakeWeb { _ in (200, "{}", [:]) }, now: { start })
        await #expect(throws: PebbleError.loginNotRemoved) { try await client.signOut() }
        #expect(await client.login == nil)
    }

    @Test func aLoginBelongsToOneAddress() async throws {
        let logins = MemoryLogins(login("old"))
        let other = PebbleAddress("https://pebble.example:8443")!
        #expect(await PebbleClient(address: other, store: logins, now: { start }).login == nil)
        let web = FakeWeb { _ in (200, answer("new"), [:]) }
        try await PebbleClient(address: other, store: logins, transport: web, now: { start })
            .signIn(username: "sam", password: "x")
        #expect(Array(logins.kept.keys) == ["https://pebble.example:8443"])
    }

    /// An iPhone can start the app while it is locked.
    @Test func aLockedLoginIsReadLater() async throws {
        let (web, logins) = (FakeWeb { _ in (200, "{}", [:]) }, MemoryLogins(login("old")))
        logins.state.withLock { $0.isLocked = true }
        let client = PebbleClient(address: home, store: logins, transport: web, now: { start })
        #expect(await client.isLocked)
        await #expect(throws: PebbleError.loginLocked) { try await client.data(["x"]) }
        #expect(await web.asked.isEmpty)
        logins.state.withLock { $0.isLocked = false }
        _ = try await client.data(["x"])
        #expect(await web.logins == ["old"])
        #expect(await !client.isLocked)
    }

    @Test func aLoginOfSomebodyElseDoesNotStayBehind() async throws {
        let logins = MemoryLogins(login("old", user: "robin"))
        logins.state.withLock { $0.isLocked = true }
        let web = FakeWeb { _ in (200, answer("new"), [:]) }
        let client = PebbleClient(address: home, store: logins, transport: web, now: { start })
        try await client.signIn(username: "sam", password: "x")
        #expect(await client.login?.userID == "sam")
        #expect(logins.kept.isEmpty)
    }

    @Test func anEndedLoginIsNone() async {
        let client = PebbleClient(address: home, store: MemoryLogins(login("old")), now: { start + 86_400 })
        #expect(await client.login == nil)
    }

    @Test func theTokenIsNeverPrinted() {
        let login = login("old")
        var dumped = ""
        dump(login, to: &dumped)
        for text in ["\(login)", String(reflecting: login), dumped, "\([login])"] {
            #expect(!text.contains(login.token) && text.contains("sam"))
        }
    }

    #if os(macOS)
        /// No question of macOS comes up, and afterwards it may ask again.
        @Test func theKeychainCanBeReadWithoutAQuestion() {
            func isAllowed() -> Bool { KeychainLogins.questions.areAllowed() }
            #expect(isAllowed() && KeychainLogins(service: "test").quietly(isAllowed))
            #expect(!KeychainLogins(service: "test", mayAsk: false).quietly(isAllowed))
            #expect(isAllowed())
        }
    #endif

    @Test func whatTheKeychainIsAskedFor() throws {
        let keychain = KeychainLogins(service: "test")
        let entry = keychain.entry(home)
        #expect(entry[kSecAttrAccount] as? String == "https://pebble.example")
        #expect(entry[kSecAttrService] as? String == "test" && entry[kSecAttrSynchronizable] as? Bool == false)
        let access = try keychain.values(login("old"))[kSecAttrAccessible]
        #expect(access as! CFString == kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
        #expect(entry[kSecAttrAccessGroup] == nil)
        let shared = KeychainLogins(service: "test", group: "group").entry(home)
        #expect(shared[kSecAttrAccessGroup] as? String == "group")
    }
}

@Suite(.timeLimit(.minutes(1))) struct RequestTests {
    let clock = Clock()
    func client(_ web: FakeWeb, _ logins: MemoryLogins = MemoryLogins(login("old"))) -> PebbleClient {
        PebbleClient(address: home, store: logins, transport: web, now: { [clock] in clock.now })
    }

    @Test func sendsTheLoginToPebbleOnly() async throws {
        let web = FakeWeb { _ in (200, #"["a"]"#, [:]) }
        let answer: [String] = try await client(web).json(["v1", "api", "x"], method: "POST", json: ["b": 1])
        #expect(answer == ["a"])
        let request = try #require(await web.asked.first)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(login("old").token)")
        #expect(home.contains(request.url) && !request.httpShouldHandleCookies)
        #expect(request.httpBody == Data(#"{"b":1}"#.utf8))
    }

    @Test func pebblesNamesHaveUnderscores() async throws {
        struct Card: Codable, Equatable { let cycleId: String }
        let web = FakeWeb { _ in (200, #"{"cycle_id":"c1"}"#, [:]) }
        let answer: Card = try await client(web).json(["x"], method: "POST", json: Card(cycleId: "c2"))
        #expect(answer == Card(cycleId: "c1"))
        #expect(await web.asked.first?.httpBody == Data(#"{"cycle_id":"c2"}"#.utf8))
        let words = FakeWeb { _ in (200, #"{"my_key":1}"#, [:]) }
        #expect(try await client(words).json(["x"]) == ["my_key": 1])
    }

    @Test func nobodyLoggedInAsksNothing() async {
        let web = FakeWeb { _ in (200, "{}", [:]) }
        await #expect(throws: PebbleError.signedOut) { try await client(web, MemoryLogins()).data(["x"]) }
        #expect(await web.asked.isEmpty)
    }

    @Test func aLoginPebbleRefusesIsForgotten() async {
        let (web, logins) = (FakeWeb { _ in (401, "{}", [:]) }, MemoryLogins(login("old")))
        let client = client(web, logins)
        await #expect(throws: PebbleError.signedOut) { try await client.data(["x"]) }
        #expect(await web.asked.count == 1 && logins.kept.isEmpty)
    }

    @Test func pebblesOwnWordsForARefusal() async {
        let web = FakeWeb { _ in (409, #"{"error":"stale cycle_id"}"#, [:]) }
        await #expect(throws: PebbleError.refused(status: 409, message: "stale cycle_id")) {
            try await client(web).data(["x"])
        }
        let gone = FakeWeb { _ in throw URLError(.cannotFindHost) }
        await #expect(throws: PebbleError.unreachable(.cannotFindHost)) { try await client(gone).data(["x"]) }
    }

    @Test func renewsOnceForManyRequests() async throws {
        let (web, logins) = (
            FakeWeb {
                $0.url!.path() == "/v1/api/auth/refresh"
                    ? (200, answer("new", issued: start + 4000), [:]) : (200, "{}", [:])
            },
            MemoryLogins(login("old"))
        )
        let client = client(web, logins)
        _ = try await client.data(["x"])
        #expect(await web.logins == ["old"])
        clock.pass(4000)
        async let one = client.data(["x"])
        async let two = client.data(["x"])
        _ = try await (one, two)
        #expect(await web.paths.filter { $0 == "/v1/api/auth/refresh" }.count == 1)
        #expect(await web.logins == ["old", "old", "new", "new"])
        #expect(logins.kept.values.map(\.token) == [token("new", issued: start + 4000)])
    }

    /// The device locks just as the new login is to be saved.
    @Test func aRenewalThatCannotBeSavedLeavesTheOldLogin() async throws {
        let logins = MemoryLogins(login("old"))
        let web = FakeWeb {
            guard $0.url!.path() == "/v1/api/auth/refresh" else { return (200, "{}", [:]) }
            logins.state.withLock { $0.isLocked = true }
            return (200, answer("new", issued: start + 4000), [:])
        }
        clock.pass(4000)
        _ = try await client(web, logins).data(["x"])
        #expect(await web.logins == ["old", "new"])
        #expect(Array(logins.kept.values) == [login("old")])
    }

    /// The share sheet is another process with the same entry.
    @Test func takesTheLoginAnExtensionRenewed() async throws {
        let logins = MemoryLogins(login("old"))
        let web = FakeWeb { ($0.value(forHTTPHeaderField: "Authorization")!.hasSuffix(".old") ? 401 : 200, "{}", [:]) }
        let client = client(web, logins)
        #expect(await client.login == login("old"))
        try logins.save(login("other"), for: home)
        _ = try await client.data(["x"])
        #expect(await web.logins == ["old", "other"])
        #expect(Array(logins.kept.values) == [login("other")])
    }

    @Test func cancelledIsNotUnreachable() async {
        for error in [URLError(.cancelled), CancellationError()] as [any Error] {
            let web = FakeWeb { _ in throw error }
            await #expect(throws: PebbleError.cancelled) { try await client(web).data(["x"]) }
        }
    }

    @Test(arguments: [
        (PebbleError.unreachable(.timedOut), true), (.unreachable(.networkConnectionLost), true), (.cancelled, true),
        (.notPebble, true), (.refused(status: 502, message: ""), true), (.refused(status: 503, message: ""), false),
        (.refused(status: 409, message: ""), false), (.unreachable(.cannotFindHost), false), (.signedOut, false),
        (.loginLocked, false),
    ])
    func whatMayHaveArrived(_ problem: PebbleError, _ may: Bool) { #expect(problem.mayHaveArrived == may) }

    @Test func aFailedRenewalKeepsTheLogin() async throws {
        let web = FakeWeb {
            if $0.url!.path() == "/v1/api/auth/refresh" { throw URLError(.timedOut) }
            return (200, "{}", [:])
        }
        clock.pass(4000)
        _ = try await client(web).data(["x"])
        #expect(await web.logins == ["old", "old"])
    }

    @Test(arguments: [401, 403])
    func aRefusedRenewalEndsTheLogin(_ status: Int) async {
        let (web, logins) = (FakeWeb { _ in (status, "{}", [:]) }, MemoryLogins(login("old")))
        clock.pass(4000)
        await #expect(throws: PebbleError.signedOut) { try await client(web, logins).data(["x"]) }
        #expect(logins.kept.isEmpty)
    }

    @Test func aRenewalForSomebodyElseIsNotTaken() async throws {
        let web = FakeWeb {
            ($0.url!.path() == "/v1/api/auth/refresh") ? (200, answer("other", user: "robin"), [:]) : (200, "{}", [:])
        }
        clock.pass(4000)
        let client = client(web)
        _ = try await client.data(["x"])
        #expect(await client.login?.userID == "sam")
    }

    /// Logged out while pebble was still renewing: the answer comes too late.
    @Test func aLateRenewalDoesNotLogInAgain() async throws {
        let (reached, open) = (AsyncStream.makeStream(of: Void.self), AsyncStream.makeStream(of: Void.self))
        let logins = MemoryLogins(login("old"))
        let web = FakeWeb {
            guard $0.url!.path() == "/v1/api/auth/refresh" else { return (200, "{}", [:]) }
            reached.continuation.finish()
            for await _ in open.stream {}
            return (200, answer("new"), [:])
        }
        clock.pass(4000)
        let client = client(web, logins)
        let late = Task { try await client.data(["x"]) }
        for await _ in reached.stream {}
        try await client.signOut()
        open.continuation.finish()
        await #expect(throws: PebbleError.signedOut) { try await late.value }
        #expect(await client.login == nil && logins.kept.isEmpty)
    }
}

/// People who come and go while pebble is still thinking.
@Suite(.timeLimit(.minutes(1))) struct LateAnswerTests {
    let gate = Gate()
    let logins = MemoryLogins(login("old"))

    /// The first request to `path` waits at the gate, then gets `late`. Signing in makes it Robin.
    func web(_ path: String, _ late: (Int, String)) -> FakeWeb {
        let isFirst = OSAllocatedUnfairLock(initialState: true)
        return FakeWeb { [gate] in
            if $0.url!.path() == path,
                isFirst.withLock({ first in
                    defer { first = false }
                    return first
                })
            {
                await gate.wait()
                return (late.0, late.1, [:])
            }
            return (200, $0.url!.path().hasSuffix("login") ? answer("robins", user: "robin") : "{}", [:])
        }
    }
    func client(_ web: FakeWeb, now: Date = start) -> PebbleClient {
        PebbleClient(address: home, store: logins, transport: web, now: { now })
    }

    @Test func aMessageNeverGoesOutAsSomebodyElse() async throws {
        let web = web("/send", (401, "{}"))
        let client = client(web)
        let sending = Task { try await client.data(["send"], method: "POST", json: "from Sam") }
        await gate.isReached()
        try await client.signOut()
        try await client.signIn(username: "robin", password: "x")
        gate.open()
        await #expect(throws: PebbleError.signedOut) { try await sending.value }
        #expect(await web.paths.filter { $0 == "/send" }.count == 1)
        #expect(await client.login?.userID == "robin")
    }

    /// Written by Sam, and Kim has logged in before it went out.
    @Test func whatSomebodyElseWroteIsNotSent() async throws {
        let web = FakeWeb { _ in (200, #"{"status":"ok"}"#, [:]) }
        let client = PebbleClient(
            address: home, store: MemoryLogins(login("old", user: "kim")), transport: web, now: { start })
        await #expect(throws: PebbleError.signedOut) {
            _ = try await client.data(["v1", "send"], method: "POST", json: ["message": "private"], as: "sam")
        }
        #expect(await web.asked.isEmpty)
        _ = try await client.data(["v1", "send"], method: "POST", json: ["message": "mine"], as: "kim")
        #expect(await web.asked.count == 1)
    }

    @Test func aMessageThatWaitedForARenewalNeither() async throws {
        let web = web("/v1/api/auth/refresh", (200, answer("new")))
        let client = client(web, now: start + 4000)
        let sending = Task { try await client.data(["send"], method: "POST", json: "from Sam") }
        await gate.isReached()
        try await client.signOut()
        try await client.signIn(username: "robin", password: "x")
        gate.open()
        await #expect(throws: PebbleError.signedOut) { try await sending.value }
        #expect(await !web.paths.contains("/send"))
    }

    @Test func anAnswerFromBeforeSigningOutIsDropped() async throws {
        let client = client(web("/chats", (200, "private")))
        let asking = Task { try await client.data(["chats"]) }
        await gate.isReached()
        try await client.signOut()
        gate.open()
        await #expect(throws: PebbleError.cancelled) { try await asking.value }
    }

    @Test func aLateSignInDoesNotLogInAfterSigningOut() async throws {
        let client = client(web("/v1/api/auth/login", (200, answer("late"))))
        let signingIn = Task { try await client.signIn(username: "sam", password: "x") }
        await gate.isReached()
        try await client.signOut()
        gate.open()
        await #expect(throws: PebbleError.cancelled) { try await signingIn.value }
        #expect(await client.login == nil && logins.kept.isEmpty)
    }

    @Test func aLateSignInDoesNotTouchTheNextAddress() async throws {
        let web = web("/v1/api/auth/login", (200, answer("late")))
        let old = client(web)
        let signingIn = Task { try await old.signIn(username: "sam", password: "x") }
        await gate.isReached()
        try await old.signOut()
        let next = PebbleClient(
            address: PebbleAddress("https://next.example")!, store: logins, transport: web, now: { start })
        try await next.signIn(username: "robin", password: "x")
        gate.open()
        await #expect(throws: PebbleError.cancelled) { try await signingIn.value }
        #expect(Array(logins.kept.keys) == ["https://next.example"])
    }

    @Test func onlyTheLastSignInCounts() async throws {
        let client = client(web("/v1/api/auth/login", (200, answer("late"))))
        let first = Task { try await client.signIn(username: "sam", password: "x") }
        await gate.isReached()
        try await client.signIn(username: "robin", password: "x")
        gate.open()
        await #expect(throws: PebbleError.cancelled) { try await first.value }
        #expect(await client.login?.userID == "robin")
    }

    /// The old login is refused after the same person logged in again.
    @Test func aRefusalOfAnOldLoginLeavesTheNewOne() async throws {
        let isFirst = OSAllocatedUnfairLock(initialState: true)
        let web = FakeWeb { [gate] in
            if $0.url!.path().hasSuffix("login") { return (200, answer("new"), [:]) }
            if isFirst.withLock({ first in
                defer { first = false }
                return first
            }) {
                await gate.wait()
                return (401, "{}", [:])
            }
            return (200, "{}", [:])
        }
        let client = client(web)
        let asking = Task { try await client.data(["x"]) }
        await gate.isReached()
        try await client.signIn(username: "sam", password: "x")
        gate.open()
        _ = try await asking.value
        #expect(await web.logins == ["old", nil, "new"])
        #expect(await client.login?.token == token("new"))
        #expect(logins.kept.values.map(\.token) == [token("new")])
    }

    /// The app logs out while its share sheet is renewing the login.
    @Test(arguments: [nil, login("robins", user: "robin")])
    func anExtensionDoesNotBringTheLoginBack(_ next: Login?) async throws {
        let sheet = client(web("/v1/api/auth/refresh", (200, answer("new"))), now: start + 4000)
        let asking = Task { try await sheet.data(["x"]) }
        await gate.isReached()
        try logins.removeAll()
        if let next { try logins.save(next, for: home) }
        gate.open()
        await #expect(throws: PebbleError.signedOut) { try await asking.value }
        #expect(Array(logins.kept.values) == [next].compactMap { $0 })
    }

    /// A login that is refused takes only its own entry with it.
    @Test(arguments: [home, PebbleAddress("https://next.example")!])
    func aRefusalLeavesTheLoginOfSomebodyElse(_ address: PebbleAddress) async throws {
        let client = client(web("/x", (401, "{}")))
        let asking = Task { try await client.data(["x"]) }
        await gate.isReached()
        try logins.removeAll()
        try logins.save(login("robins", user: "robin"), for: address)
        gate.open()
        await #expect(throws: PebbleError.signedOut) { try await asking.value }
        #expect(logins.kept == [address.originText: login("robins", user: "robin")])
    }

    /// Only the time since the login came counts, not the difference to pebble's clock.
    @Test(arguments: [-90_000.0, 7200, 90_000])
    func aWrongClockDoesNotMatter(_ ahead: TimeInterval) async throws {
        let web = FakeWeb { _ in (200, answer("new"), [:]) }
        let client = PebbleClient(address: home, store: MemoryLogins(), transport: web, now: { start + ahead })
        try await client.signIn(username: "sam", password: "x")
        for _ in 0..<3 { _ = try await client.data(["x"]) }
        #expect(await !web.paths.contains("/v1/api/auth/refresh"))
        #expect(await client.login?.expires == start + ahead + 86_400)
    }
}

/// The real network code, against localhost.
@Suite(.timeLimit(.minutes(1))) struct WebTransportTests {
    @Test func doesNotFollowARedirect() async throws {
        let other = try await LocalServer("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}")
        let server = try await LocalServer(
            "HTTP/1.1 302 Found\r\nLocation: \(other.address.url)\r\nSet-Cookie: a=b; Path=/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        )
        defer {
            other.stop()
            server.stop()
        }
        let logins = MemoryLogins()
        try logins.save(login("old"), for: server.address)
        let client = PebbleClient(address: server.address, store: logins, now: { start })
        for _ in 0..<2 {
            await #expect(throws: PebbleError.notPebble) { try await client.data(["x"]) }
        }
        let asked = server.requests.withLock { $0 }
        #expect(asked.count == 2 && asked.allSatisfy { $0.contains("Authorization: Bearer \(login("old").token)") })
        #expect(other.requests.withLock { $0 }.isEmpty)
    }

    /// Also when a request does not say so itself.
    @Test func aCookieIsNeverSentBack() async throws {
        let server = try await LocalServer(
            "HTTP/1.1 200 OK\r\nSet-Cookie: a=b; Path=/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        defer { server.stop() }
        let transport = WebTransport()
        for _ in 0..<2 { _ = try await transport.send(URLRequest(url: server.address.url)) }
        let asked = server.requests.withLock { $0 }
        #expect(asked.count == 2 && !asked[1].lowercased().contains("cookie:"))
    }
}
