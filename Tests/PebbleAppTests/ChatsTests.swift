import AppKit
import PebbleProtocol
import Testing
import os

@testable import PebbleApp
@testable import PebbleKit

/// Whose login is kept. The test changes it while something runs.
final class Logins: LoginStore {
    private let login: OSAllocatedUnfairLock<Login?>
    /// Like a login that macOS gives only after a question.
    let isRefused = OSAllocatedUnfairLock(initialState: false)
    init(_ person: String?) { login = OSAllocatedUnfairLock(initialState: person.map(Self.login)) }
    static func token(_ person: String) -> String {
        let now = Int(Date.now.timeIntervalSince1970)
        let times = Data("{\"sub\":\"\(person)\",\"iat\":\(now),\"exp\":\(now + 86400)}".utf8).base64EncodedString()
        return "a.\(times.replacing("=", with: "")).\(person)"
    }
    static func login(_ person: String) -> Login {
        Login(token: token(person), userID: person, permissions: nil, received: .now)!
    }
    func login(for address: PebbleAddress) throws -> Login? {
        if isRefused.withLock({ $0 }) { throw LoginLocked() }
        return login.withLock { $0 }
    }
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
    /// How the chats here ask. Changes when it is told to.
    private var mode = "ask"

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
    /// A pebble that has something to choose from.
    static func withChoices(usual: String = "ask", now: String? = nil) async -> ChatPebble {
        let web = ChatPebble([
            "api/models": (200, #"{"models":[{"alias":"big","model":"big-4"}],"default_alias":"small"}"#),
            "api/projects": (200, #"{"projects":[{"project_id":"p","name":"Tea"}]}"#),
            "approval-default": (200, #"{"mode":"\#(usual)","judge":true}"#), "approval-mode": (200, ""),
        ])
        await web.set(mode: now ?? usual)
        return web
    }
    func set(mode: String) { self.mode = mode }
    func answer(_ path: String, _ status: Int, _ text: String) { answers[path] = (status, text) }
    func on(_ path: String, _ action: @escaping @Sendable () async -> Void) { before[path] = action }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url!.path()
        let key = answers.keys.first { path.hasSuffix($0) }
        let body = request.httpBody.flatMap { JSONValue($0) }
        asked.append(
            ([request.httpMethod!, key ?? path]
                + ["message", "persona", "model", "project_id", "mode"].compactMap { body?[$0]?.string })
                .joined(separator: " "))
        if let key { await before[key]?() }
        var (status, text) = key.flatMap { answers[$0] } ?? (200, "{}")
        if key == "approval-mode", text.isEmpty {
            mode = body?["mode"]?.string ?? mode
            text = #"{"ok":true,"mode":"\#(mode)","allowed":["ask","auto"],"judge":true}"#
        }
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

    /// A refusal counts as no login. Logging out needs no reading.
    @Test func aLoginThatMacOSDoesNotGive() throws {
        let (logins, address) = (Logins("sam"), PebbleAddress("https://pebble.example")!)
        logins.isRefused.withLock { $0 = true }
        var kept = KeptLogin(store: logins)
        kept.follow(webLogin: Logins.token("kim"), at: address)
        logins.isRefused.withLock { $0 = false }
        #expect(try logins.login(for: address)?.userID == "sam")
        logins.isRefused.withLock { $0 = true }
        kept.follow(webLogin: nil, at: address)
        logins.isRefused.withLock { $0 = false }
        #expect(try logins.login(for: address) == nil)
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

/// The menus of the start page.
@MainActor @Suite(.timeLimit(.minutes(1))) struct StartTests {
    private let click = Press(source: .person)

    private func chats(_ web: ChatPebble) async -> Chats {
        let chats = Chats(
            client: PebbleClient(
                address: PebbleAddress("https://pebble.example")!, store: Logins("sam"), transport: web))
        await chats.readLogin()
        await chats.loadChoices()
        chats.draft.text = "Hello"
        return chats
    }
    private func send(_ chats: Chats) async {
        let following = Task {
            while chats.live == nil, !Task.isCancelled { await Task.yield() }
            await chats.live?.run()
        }
        await chats.send()
        following.cancel()
    }
    /// What told pebble something, in its order.
    private func told(_ web: ChatPebble) async -> [String] {
        await web.asked.filter { $0.hasPrefix("POST") && !$0.hasSuffix("/open") }
    }

    @Test func modelAndProjectGoAlong() async {
        let web = await ChatPebble.withChoices()
        let chats = await chats(web)
        #expect(chats.usualModel == "small" && chats.nextAsking == .ask)
        (chats.model, chats.project) = ("big", "p")
        await send(chats)
        #expect(await told(web) == ["POST workstreams/new chat big p", "POST send Hello"])
    }

    /// It is said, and the next chat does not quietly begin with something else.
    @Test func aModelThatIsGoneIsNotUsed() async {
        let web = await ChatPebble.withChoices()
        let chats = await chats(web)
        (chats.model, chats.project) = ("big", "p")
        await web.answer("api/models", 200, #"{"models":[]}"#)
        await web.answer("api/projects", 200, #"{"projects":[]}"#)
        await chats.loadChoices()
        #expect(chats.model == nil && chats.project == nil && chats.draft.text == "Hello")
        #expect(
            chats.draft.problem
                == "The model big is not there any more. The project Tea is not there any more. Please choose again.")
    }

    @Test(arguments: [500, 403]) func whatCannotBeLoadedJustNowStaysChosen(_ status: Int) async {
        let web = await ChatPebble.withChoices()
        let chats = await chats(web)
        (chats.model, chats.project) = ("big", "p")
        for path in ["api/models", "api/projects", "approval-default"] { await web.answer(path, status, "{}") }
        let before = chats.choices
        await chats.loadChoices()
        #expect(chats.choices == before && chats.draft.problem == nil)
        await send(chats)
        #expect(await told(web).first == "POST workstreams/new chat big p")
    }

    /// Set before the first message, and only for this chat.
    @Test func autoIsSetBeforeTheFirstMessage() async throws {
        let web = await ChatPebble.withChoices()
        let chats = await chats(web)
        try chats.choose(.auto, press: click)
        #expect(chats.nextAsking == .auto)
        await send(chats)
        #expect(
            await told(web) == ["POST workstreams/new chat", "POST approval-mode auto", "POST send Hello"])
        #expect(chats.nextAsking == .ask)
    }

    @Test func onlyAPersonChoosesLessAsking() async throws {
        let chats = await chats(await ChatPebble.withChoices())
        #expect(throws: Obstacle.notAPerson) { try chats.choose(.auto, press: Press(source: .software)) }
        #expect(throws: Obstacle.heldKey) { try chats.choose(.auto, press: Press(source: .person, isHeld: true)) }
        #expect(throws: (any Error).self) { try chats.choose(.fullAccess, press: click) }
        #expect(chats.nextAsking == .ask)
        try chats.choose(.auto, press: click)
        try chats.choose(.ask, press: Press(source: .software))
        #expect(chats.nextAsking == .ask)
    }

    /// Changed on another device after the page was loaded.
    @Test func whatThePageSaidHolds() async {
        let changed = await ChatPebble.withChoices(usual: "ask", now: "auto")
        await send(await chats(changed))
        #expect(await told(changed) == ["POST workstreams/new chat", "POST approval-mode ask", "POST send Hello"])
        // The other way round it asks more than the page said. Nobody has to press for that.
        let stricter = await ChatPebble.withChoices(usual: "auto", now: "ask")
        await send(await chats(stricter))
        #expect(await told(stricter) == ["POST workstreams/new chat", "POST send Hello"])
    }

    /// The page said "Auto", and nobody chose more than that.
    @Test func aChatNeverAsksLessThanThePageSaid() async {
        let full = await ChatPebble.withChoices(usual: "auto", now: "full_access")
        await send(await chats(full))
        #expect(await told(full) == ["POST workstreams/new chat", "POST approval-mode ask", "POST send Hello"])
        let never = await ChatPebble.withChoices(usual: "auto")
        await never.answer("approval-mode", 200, #"{"ok":true,"mode":"auto","allowed":[],"never_asks":true}"#)
        let chats = await chats(never)
        await send(chats)
        #expect(await never.sent.isEmpty)
        #expect(chats.draft.text == "Hello" && chats.draft.problem?.contains("never asks") == true)
    }

    @Test(arguments: [(500, "{}"), (200, #"{"ok":true,"mode":"auto","allowed":[],"never_asks":true}"#)])
    func nothingIsSentIfItCannotBeSet(_ status: Int, _ answer: String) async throws {
        let web = await ChatPebble.withChoices()
        await web.answer("approval-mode", status, answer)
        let chats = await chats(web)
        try chats.choose(.ask, press: click)
        await send(chats)
        #expect(await web.sent.isEmpty)
        #expect(chats.place == .chat("n") && chats.draft.text == "Hello" && chats.draft.problem != nil)
        // The choice still counts for the next try.
        await web.answer("approval-mode", 200, "")
        await web.set(mode: "auto")
        let run = Task { await chats.live?.run() }
        while chats.live?.chat.hasLoaded != true { await Task.yield() }
        await chats.send()
        run.cancel()
        #expect(await told(web).suffix(2) == ["POST approval-mode ask", "POST send Hello"])
    }

    @Test func nothingIsSentIfNobodyKnowsHowItAsks() async {
        let web = await ChatPebble.withChoices(usual: "auto")
        await web.answer("approval-mode", 500, "{}")
        let chats = await chats(web)
        await send(chats)
        #expect(await web.sent.isEmpty)
        #expect(chats.draft.problem?.contains("nothing was sent") == true)
    }

    /// What was set in the chat itself counts more than the start page.
    @Test func theChatItselfCountsMore() async throws {
        let web = await ChatPebble.withChoices()
        await web.answer("approval-mode", 500, "{}")
        let chats = await chats(web)
        try chats.choose(.auto, press: click)
        await send(chats)
        await web.answer("approval-mode", 200, "")
        chats.askingWasSet()
        let run = Task { await chats.live?.run() }
        while chats.live?.chat.hasLoaded != true { await Task.yield() }
        await chats.send()
        run.cancel()
        #expect(await told(web).filter { $0.contains("approval-mode") }.isEmpty)
        #expect(await web.sent.count == 1)
    }

    @Test func theNextPersonBeginsAnew() async throws {
        let chats = await chats(await ChatPebble.withChoices())
        (chats.model, chats.project) = ("big", "p")
        try chats.choose(.auto, press: click)
        await chats.signOut()
        #expect(chats.model == nil && chats.project == nil && chats.nextAsking == nil)
        #expect(chats.choices == StartChoices())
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
