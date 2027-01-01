import Foundation
import Observation
import PebbleKit
import UniformTypeIdentifiers

/// The native chats: who is logged in, which chat is shown, what is typed.
@MainActor @Observable
final class Chats {
    enum Place: Hashable {
        case new
        case chat(ListedChat.ID)
    }
    enum SignIn: Equatable {
        /// Not known yet.
        case checking
        case out
        case done
    }

    let client: PebbleClient
    private(set) var list: ChatList
    private(set) var signIn = SignIn.checking
    private(set) var userID: String?
    private(set) var name: String?
    var place = Place.new { didSet { if place != oldValue { open(place) } } }
    private(set) var live: LiveChat?
    /// How the next chat starts.
    var mode = StartMode.chat
    private(set) var choices = StartChoices()
    /// Of the next chats. Nil: pebble's usual one.
    var model: StartChoices.Model.ID?
    var project: StartChoices.Project.ID?
    /// How a chat should ask, until pebble has taken it. Without a press it is
    /// only what the start page showed.
    private struct Asking {
        let kind: ApprovalMode.Kind
        var press: Press?
    }
    private var asking: [Place: Asking] = [:]
    /// Pebble's page instead, for what is not native yet.
    var showsWebPage = false
    private var drafts: [Place: Draft] = [:]
    /// Made here and not in the list yet.
    private var made: [ListedChat.ID: ListedChat] = [:]
    /// The web page and the connection of this Mac use the same login.
    @ObservationIgnored var loginChanged: (HTTPCookie?) async -> Void = { _ in }
    @ObservationIgnored private var given: HTTPCookie?
    @ObservationIgnored private var hasArrived = false
    /// What the web page shows belongs to the one before.
    @ObservationIgnored var personChanged: () -> Void = {}

    init(client: PebbleClient) {
        self.client = client
        list = ChatList(client: client)
    }

    // MARK: Login

    /// Pebble renews the login now and then, and it can end.
    func followLogin() async {
        while !Task.isCancelled {
            await readLogin()
            try? await Task.sleep(for: .seconds(20))
        }
    }

    func readLogin() async {
        if await client.isLocked { return }
        let login = await client.login
        let cookie = await client.cookie(named: DeviceConnection.cookieName)
        if login?.userID != userID { forget() }
        userID = login?.userID
        if cookie?.value != given?.value {
            (given, hasArrived) = (cookie, false)
            await loginChanged(cookie)
            if given?.value == cookie?.value { hasArrived = true }
        }
        signIn = login == nil ? .out : .done
        if let person = userID, name == nil, let name = try? await client.personName(), person == userID {
            self.name = name
        }
    }

    func signOut() async {
        // The login is forgotten here even if pebble does not answer.
        try? await client.signOut()
        await readLogin()
    }

    /// Somebody has logged out on the web page, or in as somebody else. Then the
    /// login here ends, too. `token`: the login the web page has now.
    @discardableResult
    func follow(webLogin token: String?) -> Task<Void, Never>? {
        // Until it has the one from here, there is nothing to compare.
        guard hasArrived, let given, let userID, token != given.value else { return nil }
        if let token {
            if Login.person(in: token) == userID { return nil }
            // That login stays.
            self.given = nil
        }
        return Task { await signOut() }
    }

    /// Nothing of one person is shown to the next.
    private func forget() {
        personChanged()
        (drafts, made, live, name) = ([:], [:], nil, nil)
        (place, showsWebPage, list) = (.new, false, ChatList(client: client))
        (choices, model, project, asking) = (StartChoices(), nil, nil, [:])
    }

    // MARK: The next chat

    func loadChoices() async {
        let person = userID
        let new = await client.startChoices(before: choices)
        guard person == userID else { return }
        // What is gone cannot be chosen any more. That is said, because the next chat
        // would begin in another way than the person wanted.
        var gone: [String] = []
        if let model, !new.models.contains(where: { $0.id == model }) {
            gone.append("The model \(model.showingHidden)")
            self.model = nil
        }
        if let project, !new.projects.contains(where: { $0.id == project }) {
            gone.append("The project \((choices.projects.first { $0.id == project }?.name ?? project).showingHidden)")
            self.project = nil
        }
        choices = new
        if !gone.isEmpty {
            drafts[.new, default: Draft()].problem =
                gone.map { $0 + " is not there any more." }.joined(separator: " ") + " Please choose again."
        }
    }

    /// The model without a choice.
    var usualModel: String? { mode == .coordinator ? choices.usualCoordinatorModel : choices.usualModel }
    /// How the next chat asks. Nil: not known.
    var nextAsking: ApprovalMode.Kind? { asking[.new]?.kind ?? choices.usualMode }

    /// For the next chat only. Full access is given in the chat itself.
    func choose(_ kind: ApprovalMode.Kind, press: Press) throws(Obstacle) {
        if kind != .ask {
            guard kind == .auto else { throw .noAlways }
            if press.isHeld { throw .heldKey }
            if press.source == .software { throw .notAPerson }
        }
        asking[.new] = Asking(kind: kind, press: press)
    }

    /// The person has set it in the chat itself.
    func askingWasSet() { asking[place] = nil }

    /// Before the first message, so that nothing runs in another way than the
    /// start page said.
    private func settleAsking(_ chat: LiveChat, _ place: Place, as person: String?) async throws {
        guard let wish = asking[place] else { return }
        await chat.refreshMode()
        guard let now = chat.mode, now.kind != .unknown else { throw Problem.askingNotKnown }
        // Nothing can change that in the chat.
        guard now.kind != .neverAsks else { throw Problem.neverAsks }
        if now.kind != wish.kind {
            if let press = wish.press {
                try await chat.setMode(wish.kind, press: press, as: person)
            } else if now.kind.asksLess(than: wish.kind) {
                // Nobody chose anything, so only asking is sure to be right.
                try await chat.setMode(.ask, press: Press(source: .software), as: person)
            }
        }
        asking[place] = nil
    }

    enum Problem: Error { case askingNotKnown, neverAsks }

    // MARK: The chat that is shown

    var shown: ListedChat? {
        guard case .chat(let id) = place else { return nil }
        return (list.pinned + list.recent).first { $0.id == id } ?? made[id]
    }

    private func open(_ place: Place) {
        if case .chat(let id) = place, live?.id == id { return }
        live = shown.map { LiveChat(client: client, $0) }
    }

    // MARK: Typing and sending

    /// Each chat keeps what was typed in it.
    var draft: Draft {
        get { drafts[place] ?? Draft() }
        set { drafts[place] = newValue }
    }

    func send() async {
        let (place, person) = (place, userID)
        guard let draft = drafts[place], draft.canBeSent else { return }
        // What is typed from now on belongs to the next message.
        drafts[place] = Draft(isSending: true)
        var target = place
        do {
            let chat: LiveChat
            if place == .new {
                let new = try await list.make(
                    model: model, project: project, persona: mode.persona, isCoordinator: mode == .coordinator)
                asking[.chat(new.id)] = asking[.new] ?? choices.usualMode.map { Asking(kind: $0) }
                asking[.new] = nil
                made[new.id] = new
                target = .chat(new.id)
                (drafts[target], drafts[place]) = (drafts[place], nil)
                chat = LiveChat(client: client, new)
                // The person may have gone to another chat meanwhile.
                if self.place == place {
                    live = chat
                    self.place = target
                }
                try await ready(chat)
            } else if let live {
                chat = live
            } else {
                throw LiveChat.Problem.notReady
            }
            try await settleAsking(chat, target, as: person)
            var files: [Attachment] = []
            for file in draft.files {
                files.append(try await chat.attach(file.data, name: file.name, type: file.type, as: person))
            }
            try await chat.send(draft.text, files, as: person)
            drafts[target]?.isSending = false
            await list.refresh()
        } catch {
            // Nothing is there any more if somebody else has logged in.
            guard person == userID, let typed = drafts[target] else { return }
            drafts[target] = draft.followed(by: typed)
            drafts[target]?.problem = Words.problem(error)
        }
    }

    /// The view follows the new chat, and its history has to be there first. If
    /// the person has left it, nobody follows, and the text stays in its box.
    private func ready(_ chat: LiveChat) async throws {
        for _ in 0..<200 {
            if chat.chat.hasLoaded { return }
            if case .ended(let problem) = chat.connection { throw problem }
            guard live === chat else { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw LiveChat.Problem.notReady
    }

    /// What pebble had not begun with comes back into the box.
    func stop() async {
        guard let live else { return }
        let (place, person) = (place, userID)
        do {
            let back = try await live.stop(force: live.chat.isStopping)
            guard !back.isEmpty, person == userID else { return }
            var draft = drafts[place] ?? Draft()
            draft.text = (back + [draft.text]).filter { !$0.isEmpty }.joined(separator: "\n\n")
            drafts[place] = draft
        } catch {
            guard person == userID else { return }
            drafts[place, default: Draft()].problem = Words.problem(error)
        }
    }

    func retry() async { await change { try await $0.retry() } }
    func takeBack(_ queued: Chat.Queued) async {
        let (place, person) = (place, userID)
        await change { [self] live in
            guard try await live.takeBack(queued), person == userID else { return }
            var draft = drafts[place] ?? Draft()
            draft.text = [queued.text, draft.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
            drafts[place] = draft
        }
    }
    func pin(_ chat: ListedChat, _ isPinned: Bool) async { try? await list.pin(chat.id, isPinned) }

    private func change(_ action: (LiveChat) async throws -> Void) async {
        guard let live else { return }
        let (place, person) = (place, userID)
        do { try await action(live) } catch {
            if person == userID { drafts[place, default: Draft()].problem = Words.problem(error) }
        }
    }
}

/// The login of the native chats while they are switched off: it ends with the one
/// of the web page.
@MainActor struct KeptLogin {
    let store: any LoginStore
    /// The Keychain is not asked again for the same one.
    private var last: String??

    init(store: any LoginStore) { self.store = store }

    mutating func follow(webLogin token: String?, at address: PebbleAddress) {
        let person = token.map { Login.person(in: $0) ?? "" }
        guard last != .some(person) else { return }
        do {
            if try person == nil || store.login(for: address).map({ $0.userID != person }) == true {
                try store.removeAll()
            }
            last = .some(person)
        } catch {
            // macOS does not give it: as if there was none. Tried again the next time.
        }
    }
}

/// The four ways to start, as on the web page.
enum StartMode: String, CaseIterable, Identifiable {
    case chat = "Chat"
    case interactive = "Interactive"
    case dispatcher = "Dispatcher"
    case coordinator = "Coordinator"
    var id: Self { self }

    var persona: String? {
        switch self {
        case .chat: "chat"
        case .dispatcher: "dispatcher"
        case .interactive, .coordinator: nil
        }
    }
    var hint: String {
        switch self {
        case .chat: "Ask anything"
        case .interactive: "What should be done?"
        case .dispatcher: "What should be built?"
        case .coordinator: "What should the team work on?"
        }
    }
}

/// What is typed and not sent.
struct Draft: Equatable {
    struct File: Identifiable, Equatable {
        let id = UUID()
        let name: String
        let type: String
        let data: Data
    }
    var text = ""
    var files: [File] = []
    var isSending = false
    var problem: String?

    var isEmpty: Bool { files.isEmpty && text.allSatisfy(\.isWhitespace) }
    var canBeSent: Bool { !isSending && !isEmpty }

    /// Says right away what pebble would refuse only after the upload.
    mutating func add(_ name: String, _ data: Data) { add(name, size: data.count) { data } }

    /// Reads only what is not too large.
    mutating func add(_ name: String, size: Int, _ read: () throws -> Data) rethrows {
        let type = UTType(filenameExtension: (name as NSString).pathExtension) ?? .plainText
        let most =
            if type.conforms(to: .image) {
                Attachment.largestPicture
            } else if type.conforms(to: .audio) {
                Attachment.largestSound
            } else if type.conforms(to: .pdf) {
                Attachment.largestPDF
            } else {
                Attachment.largestText
            }
        guard size <= most else {
            problem = "\(name) is too large. At most \(most.formatted(.byteCount(style: .binary)))."
            return
        }
        files.append(File(name: name, type: type.preferredMIMEType ?? "text/plain", data: try read()))
    }

    /// Before what was typed since.
    func followed(by next: Draft) -> Draft {
        let text = [text, next.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
        return Draft(text: text, files: files + next.files)
    }
}

/// Plain words for what can go wrong.
enum Words {
    static func problem(_ error: any Error) -> String {
        switch error {
        case let problem as LiveChat.Problem:
            switch problem {
            case .queueFull: "Too many messages are waiting already."
            case .notReady: "The chat is not loaded yet. Try again in a moment."
            case .busy: "Pebble is still working on something else here."
            }
        case Chats.Problem.askingNotKnown:
            "Pebble does not say whether this chat asks before it acts, so nothing was sent."
        case Chats.Problem.neverAsks: "This pebble never asks before it acts, so nothing was sent."
        case let obstacle as Obstacle: self.obstacle(obstacle) ?? "Pebble did not take the answer."
        case let problem as PebbleError:
            switch problem {
            case .signedOut, .loginLocked: "You are not logged in any more."
            case .wrongPassword: "The name or the password is wrong."
            case .tooManyTries(let seconds):
                "Too many tries. Try again " + (seconds.map { "in \($0) seconds." } ?? "later.")
            case .passwordOff: "This pebble has no login with a password."
            case .refused(_, let message) where !message.isEmpty: message
            case .refused(let status, _): "Pebble answered with error \(status)."
            case .notPebble: "What answers at this address is not pebble."
            case .loginNotRemoved: "The login could not be removed from the Keychain."
            case .unreachable, .cancelled:
                problem.mayHaveArrived
                    ? "No answer from pebble. Look whether it arrived before you send it again."
                    : "Pebble cannot be reached."
            }
        default: error.localizedDescription
        }
    }

    /// Why a card cannot be answered. Nil: nothing worth a line.
    static func obstacle(_ obstacle: Obstacle) -> String? {
        switch obstacle {
        case .tooEarly: "That was very quick. Please press again."
        case .heldKey: nil
        case .notAPerson: "Only you can approve, with the mouse, the trackpad or a key."
        case .notAllShown: "Scroll to the end of the text to approve."
        case .unknownKind: "This app does not know this kind of request. Deny it, or answer on the web page."
        case .notYours: "Only somebody else may approve this."
        case .noAlways: "This is asked every time."
        case .answered: nil
        case .gone: "Pebble does not wait for this answer any more."
        }
    }
}
