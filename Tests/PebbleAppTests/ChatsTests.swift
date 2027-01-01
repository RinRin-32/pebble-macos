import AppKit
import PebbleProtocol
import Testing
import os

@testable import PebbleApp
@testable import PebbleKit

/// Whose login is kept. The test changes it while something runs.
final class Logins: LoginStore {
    private let login: OSAllocatedUnfairLock<Login?>
    init(_ person: String?) { login = OSAllocatedUnfairLock(initialState: person.map(Self.login)) }
    static func token(_ person: String) -> String {
        let now = Int(Date.now.timeIntervalSince1970)
        let times = Data("{\"sub\":\"\(person)\",\"iat\":\(now),\"exp\":\(now + 86400)}".utf8).base64EncodedString()
        return "a.\(times.replacing("=", with: "")).\(person)"
    }
    static func login(_ person: String) -> Login {
        Login(token: token(person), userID: person, permissions: nil, received: .now)!
    }
    func login(for address: PebbleAddress) throws -> Login? { login.withLock { $0 } }
    func save(_ new: Login, for address: PebbleAddress) throws { login.withLock { $0 = new } }
    func update(_ new: Login, for address: PebbleAddress) throws -> Bool { true }
    func removeAll() throws { login.withLock { $0 = nil } }
    func removeAll(except address: PebbleAddress) throws {}
}

/// Answers by the end of the path, and remembers what was asked.
actor ChatPebble: Transport {
    private(set) var asked: [String] = []
    private var answers: [String: (Int, String)]
    /// Runs before the answer to this path is given.
    private var before: [String: @Sendable () async -> Void] = [:]

    init(_ answers: [String: (Int, String)] = [:]) {
        self.answers = [
            "workstreams/new": (200, #"{"correlation_id":"n","ws_id":"n","target_node":"node-1"}"#),
            "n/history": (200, #"{"messages":[]}"#), "a/history": (200, #"{"messages":[]}"#),
            "api/history": (200, #"{"pinned":[],"recent":[]}"#), "send": (200, #"{"status":"ok"}"#),
            "whoami": (200, #"{"user_id":"sam","username":"Sam Example"}"#),
            "auth/login": (200, #"{"jwt":"\#(Logins.token("kim"))","user_id":"kim"}"#),
            "attachments": (200, #"{"attachment_id":"f1","filename":"a.txt","mime_type":"text/plain","size_bytes":1}"#),
        ].merging(answers) { $1 }
    }
    func on(_ path: String, _ action: @escaping @Sendable () async -> Void) { before[path] = action }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url!.path()
        let key = answers.keys.first { path.hasSuffix($0) }
        let body = request.httpBody.flatMap { JSONValue($0) }
        asked.append(
            [request.httpMethod!, key ?? path, body?["message"]?.string, body?["persona"]?.string].compactMap(\.self)
                .joined(separator: " "))
        if let key { await before[key]?() }
        let (status, text) = key.flatMap { answers[$0] } ?? (200, "{}")
        return (Data(text.utf8), Self.reply(request, status, "application/json"))
    }
    /// Stays open. In the chat comes what the test says.
    func open(_ request: URLRequest) async throws -> (AsyncThrowingStream<Data, any Error>, HTTPURLResponse) {
        let (stream, events) = AsyncThrowingStream<Data, any Error>.makeStream()
        if request.url!.path().contains("/workstreams/") { self.events = events }
        return (stream, Self.reply(request, 200, "text/event-stream"))
    }
    private(set) var events: AsyncThrowingStream<Data, any Error>.Continuation?
    func say(_ event: String) { events?.yield(Data("data: \(event)\n\n".utf8)) }
    private static func reply(_ request: URLRequest, _ status: Int, _ type: String) -> HTTPURLResponse {
        HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": type])!
    }
    var sent: [String] { asked.filter { $0.hasPrefix("POST send") } }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct ChatsTests {
    private func chats(_ web: ChatPebble) async -> Chats {
        let chats = Chats(
            client: PebbleClient(
                address: PebbleAddress("https://pebble.example")!, store: Logins("sam"), transport: web))
        await chats.readLogin()
        return chats
    }
    /// Sends like the button does, with the view following the chat that appears.
    private func send(_ chats: Chats, whenLoaded: @escaping () async -> Void = {}) async {
        let following = Task {
            while !Task.isCancelled {
                await Task.yield()
                guard let live = chats.live else { continue }
                let run = Task { await live.run() }
                while !Task.isCancelled, chats.live === live { await Task.yield() }
                run.cancel()
            }
        }
        let isSent = OSAllocatedUnfairLock(initialState: false)
        let watching = Task {
            while !isSent.withLock({ $0 }) {
                if chats.live?.chat.hasLoaded == true { return await whenLoaded() }
                await Task.yield()
            }
        }
        await chats.send()
        isSent.withLock { $0 = true }
        following.cancel()
        await watching.value
    }
    private func becomeKim(_ chats: Chats) async {
        await chats.signOut()
        try? await chats.client.signIn(username: "kim", password: "made up")
        await chats.readLogin()
    }

    @Test func aNewChatTakesTheMessageAlong() async {
        let web = ChatPebble()
        let chats = await chats(web)
        chats.draft.text = "Hello"
        chats.draft.add("a.txt", Data("x".utf8))
        await send(chats)
        #expect(chats.place == .chat("n") && chats.shown?.id == "n" && chats.draft == Draft())
        #expect(await web.asked.contains("POST workstreams/new chat"))
        #expect(await web.sent == ["POST send Hello"])
        // The next one begins empty.
        chats.place = .new
        #expect(chats.draft == Draft() && chats.live == nil)
    }

    @Test func whatFailsStaysInTheBox() async {
        let noChat = await chats(ChatPebble(["workstreams/new": (500, "{}")]))
        noChat.draft.text = "Hello"
        await send(noChat)
        #expect(noChat.place == .new && noChat.draft.text == "Hello" && noChat.draft.canBeSent)
        #expect(noChat.draft.problem != nil)
        // The chat is there by now: the text went along.
        let full = await chats(ChatPebble(["send": (200, #"{"status":"queue_full"}"#)]))
        full.draft.text = "Hello"
        await send(full)
        #expect(full.place == .chat("n") && full.draft.text == "Hello" && full.draft.canBeSent)
        #expect(full.draft.problem == "Too many messages are waiting already.")
    }

    /// Nobody loads it then. The text waits in its box.
    @Test func leavingANewChatBeforeItIsLoaded() async {
        let web = ChatPebble()
        let chats = await chats(web)
        await web.on("n/history") {
            await MainActor.run { chats.place = .chat("a") }
            // The view ends the loading.
            while !Task.isCancelled { await Task.yield() }
        }
        chats.draft.text = "Hello"
        await send(chats)
        #expect(chats.place == .chat("a") && chats.draft == Draft())
        #expect(await web.sent.isEmpty)
        chats.place = .chat("n")
        #expect(chats.draft.text == "Hello" && chats.draft.canBeSent)
    }

    @Test func eachChatKeepsItsOwnText() async {
        let chats = await chats(ChatPebble())
        chats.draft.text = "one"
        chats.place = .chat("a")
        #expect(chats.draft.text.isEmpty)
        chats.draft.text = "two"
        chats.place = .new
        #expect(chats.draft.text == "one")
    }

    /// What is typed while a message goes out is the next one.
    @Test(arguments: ["workstreams/new", "attachments", "send"], [true, false])
    func typingGoesOnWhileSending(_ moment: String, _ works: Bool) async {
        let web = ChatPebble(works ? [:] : ["send": (200, #"{"status":"queue_full"}"#)])
        let chats = await chats(web)
        chats.draft.text = "first"
        chats.draft.add("a.txt", Data("x".utf8))
        await web.on(moment) {
            await MainActor.run {
                #expect(chats.draft.text.isEmpty && chats.draft.isSending && !chats.draft.canBeSent)
                chats.draft.text = "second"
            }
        }
        await send(chats)
        #expect(await web.sent == ["POST send first"])
        #expect(chats.draft.text == (works ? "second" : "first\n\nsecond"))
        #expect(chats.draft.files.count == (works ? 0 : 1) && chats.draft.canBeSent)
        #expect((chats.draft.problem == nil) == works)
    }

    @Test func aSecondPressSendsNothing() async {
        let chats = await chats(ChatPebble())
        chats.draft.text = " \n"
        #expect(!chats.draft.canBeSent)
        chats.draft.text = "Hello"
        chats.draft.isSending = true
        #expect(!chats.draft.canBeSent)
    }

    @Test func nothingOfOnePersonIsShownToTheNext() async {
        let chats = await chats(ChatPebble())
        #expect(chats.signIn == .done && chats.name == "Sam Example")
        chats.draft.text = "private"
        await send(chats)
        chats.draft.text = "private too"
        let list = chats.list
        #expect(chats.live != nil)
        await chats.signOut()
        #expect(chats.signIn == .out && chats.name == nil && chats.userID == nil)
        #expect(chats.live == nil && chats.place == .new && chats.shown == nil)
        // Also not if the next list cannot be loaded.
        #expect(chats.list !== list)
        chats.place = .chat("n")
        #expect(chats.draft == Draft() && chats.shown == nil)
    }

    /// The login can change while a message is on its way.
    @Test(arguments: ["workstreams/new", "n/history", "attachments", "between"])
    func neverSentInTheNameOfSomebodyElse(_ moment: String) async {
        let web = ChatPebble()
        let chats = await chats(web)
        await web.on(moment) { await self.becomeKim(chats) }
        chats.draft.text = "private"
        if moment != "between" { chats.draft.add("a.txt", Data("x".utf8)) }
        await send(chats) { if moment == "between" { await self.becomeKim(chats) } }
        // Sending can give up before Kim is in.
        while chats.userID != "kim" { await Task.yield() }
        #expect(await web.sent.isEmpty)
        chats.place = .chat("n")
        #expect(chats.draft == Draft())
        chats.place = .new
        #expect(chats.draft == Draft())
    }

    @Test(arguments: ["cancel", "retry"]) func whatFailsIsNotSaidToTheNextPerson(_ moment: String) async {
        let web = ChatPebble([moment: (500, "{}")])
        let chats = await chats(web)
        chats.draft.text = "Hello"
        await send(chats)
        if moment == "cancel" { await chats.stop() } else { await chats.retry() }
        #expect(chats.draft.problem != nil)
        await web.on(moment) { await self.becomeKim(chats) }
        if moment == "cancel" { await chats.stop() } else { await chats.retry() }
        chats.place = .chat("n")
        #expect(chats.userID == "kim" && chats.draft == Draft())
    }

    /// The page and the connection of this Mac follow the login, and its end.
    @Test func theLoginIsHandedOnOnce() async {
        let chats = Chats(
            client: PebbleClient(
                address: PebbleAddress("https://pebble.example")!, store: Logins("sam"), transport: ChatPebble()))
        var given: [HTTPCookie?] = []
        chats.loginChanged = { given.append($0) }
        await chats.readLogin()
        await chats.readLogin()
        #expect(given.count == 1 && given[0]?.name == DeviceConnection.cookieName)
        #expect(given[0]?.isSecure == true && given[0]?.isHTTPOnly == true && given[0]?.domain == "pebble.example")
        await chats.signOut()
        #expect(given.count == 2 && given[1] == nil)
    }

    /// Logged out on the web page, or somebody else in: the login here ends, too.
    @Test func theWebPageLogsOutHereToo() async {
        let logins = Logins("sam")
        let chats = Chats(
            client: PebbleClient(
                address: PebbleAddress("https://pebble.example")!, store: logins, transport: ChatPebble()))
        var (given, changes) = ([HTTPCookie?](), 0)
        chats.loginChanged = { given.append($0) }
        chats.personChanged = { changes += 1 }
        // The page has nothing yet, because nothing was handed over.
        #expect(chats.follow(webLogin: nil) == nil)
        await chats.readLogin()
        #expect(chats.follow(webLogin: given[0]?.value) == nil)
        // The page renews its login by itself.
        #expect(chats.follow(webLogin: Logins.token("sam") + "2") == nil)
        #expect(changes == 1 && chats.signIn == .done)
        await chats.follow(webLogin: nil)?.value
        #expect(chats.signIn == .out && chats.userID == nil && changes == 2)
        #expect(try! logins.login(for: chats.client.address) == nil)
        #expect(chats.follow(webLogin: nil) == nil)
    }

    @Test func somebodyElseOnTheWebPage() async {
        let (logins, kim) = (Logins("sam"), Logins.token("kim"))
        let chats = Chats(
            client: PebbleClient(
                address: PebbleAddress("https://pebble.example")!, store: logins, transport: ChatPebble()))
        var given: [HTTPCookie?] = []
        chats.loginChanged = { given.append($0) }
        await chats.readLogin()
        await chats.follow(webLogin: kim)?.value
        #expect(chats.signIn == .out && given.count == 1, "Kim's login on the web page must stay")
        #expect(try! logins.login(for: chats.client.address) == nil)
    }

    /// The page has the login only after it was written there.
    @Test func whileItIsHandedOverNothingIsCompared() async {
        let chats = Chats(
            client: PebbleClient(
                address: PebbleAddress("https://pebble.example")!, store: Logins("sam"), transport: ChatPebble()))
        var early: Task<Void, Never>?
        chats.loginChanged = { [weak chats] _ in early = chats?.follow(webLogin: nil) }
        await chats.readLogin()
        #expect(early == nil && chats.signIn == .done)
    }

    @Test(arguments: [("sam", "sam"), ("kim", nil), (nil, nil)] as [(String?, String?)])
    func whileTheyAreOffTheLoginEndsToo(_ web: String?, _ stays: String?) throws {
        let (logins, address) = (Logins("sam"), PebbleAddress("https://pebble.example")!)
        var kept = KeptLogin(store: logins)
        kept.follow(webLogin: web.map(Logins.token), at: address)
        #expect(try logins.login(for: address)?.userID == stays)
    }

    @Test func aHugeFileIsNotRead() {
        var draft = Draft()
        draft.add("film.mov", size: 20 << 30) {
            Issue.record("read")
            return Data()
        }
        #expect(draft.files.isEmpty && draft.problem?.hasPrefix("film.mov is too large") == true)
    }

    @Test func tooLargeIsSaidRightAway() {
        var draft = Draft()
        draft.add("a.txt", Data(count: Attachment.largestText))
        #expect(draft.files.count == 1 && draft.problem == nil)
        draft.add("b.txt", Data(count: Attachment.largestText + 1))
        #expect(draft.files.count == 1 && draft.problem?.hasPrefix("b.txt is too large") == true)
        draft.add("c.png", Data(count: Attachment.largestText + 1))
        #expect(draft.files.map(\.type) == ["text/plain", "image/png"])
    }
}

@MainActor @Suite struct ChatViewTests {
    /// The end of the text has to be in the box of the card, and that part of the
    /// box where the chat can be seen.
    @Test func theEndCountsOnlyWhereItCanBeSeen() {
        let (box, screen) = (
            CGRect(x: 0, y: 100, width: 400, height: 200), CGRect(x: 0, y: 50, width: 400, height: 500)
        )
        func seen(_ y: CGFloat, box: CGRect = box, screen: CGRect = screen, height: CGFloat = 1) -> Bool {
            CardItemView.isSeen(CGRect(x: 0, y: y, width: 380, height: height), in: box, on: screen)
        }
        #expect(seen(290) && seen(299) && !seen(300) && !seen(99))
        #expect(!seen(290, screen: CGRect(x: 0, y: 50, width: 400, height: 200)))
        #expect(!seen(290, screen: CGRect(x: 0, y: 600, width: 400, height: 200)))
        #expect(!seen(290, height: 0) && !seen(0, box: .zero, screen: .zero))
    }

    private func step(_ id: Int, _ call: String) -> Chat.Entry {
        Chat.Entry(id: id, content: .step(Chat.Step(call: call, tool: "bash", title: "", state: .done)))
    }

    @Test func stepsBehindEachOtherAreOneRow() {
        let entries = [
            Chat.Entry(id: 1, content: .message(Chat.Message(text: "Hi"))), step(2, "a"), step(3, "b"), step(4, "c"),
            Chat.Entry(id: 5, content: .message(Chat.Message(text: "And?"))), step(6, "d"),
        ]
        let rows = ChatRow.rows(entries, waiting: ["c"])
        #expect(rows.map(\.id) == [1, 2, 5, 6])
        guard case .steps(let steps) = rows[1].content else { return #expect(Bool(false)) }
        #expect(steps.map(\.call) == ["a", "b"])
    }

    @Test func theMenuIsSortedByTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func chat(_ id: String, _ days: Double) throws -> ListedChat {
            let updated = now.addingTimeInterval(-days * 86400).ISO8601Format()
            return try #require(
                ListedChat(JSONValue(Data(#"{"ws_id":"\#(id)","title":"\#(id)","updated":"\#(updated)"}"#.utf8))!))
        }
        let recent = try [chat("Ahead", -0.01), chat("Tea", 0), chat("Bread", 1), chat("Soup", 7), chat("Old tea", 8)]
        func sections(_ search: String = "") throws -> [String] {
            ChatSection.sections(
                pinned: try [chat("Plan", 30)], recent: recent, search: search, now: now, calendar: calendar
            )
            .map { "\($0.title): \($0.chats.map(\.id).joined(separator: ","))" }
        }
        #expect(
            try sections() == [
                "Pinned: Plan", "Today: Ahead,Tea", "Yesterday: Bread", "Last 7 days: Soup", "Earlier: Old tea",
            ])
        #expect(try sections(" TEA") == ["Today: Tea", "Earlier: Old tea"])
    }

    @Test func theNativeChatsAreOffAtFirst() {
        let store = MemoryDefaults()
        let first = Preferences(store: store)
        #expect(!first.nativeChats)
        first.nativeChats = true
        #expect(Preferences(store: store).nativeChats)
    }
}
