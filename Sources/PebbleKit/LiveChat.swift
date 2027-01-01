import Foundation
import Observation
import PebbleProtocol

/// One chat on pebble, kept up to date for the views of both apps.
@MainActor @Observable
public final class LiveChat {
    public enum Connection: Equatable, Sendable {
        case connecting, connected
        /// Tries again by itself.
        case lost(PebbleError)
        case ended(PebbleError)
    }
    public enum Sent: Equatable, Sendable { case working, queued }
    public enum Problem: Error, Equatable {
        /// Too many messages wait already.
        case queueFull
        /// Not while pebble is working, or while somebody else's turn runs.
        case busy
    }

    public private(set) var chat = Chat() {
        didSet { if chat.cards != oldValue.cards { updateCards() } }
    }
    /// The open cards, as the views show them.
    public private(set) var cards: [OpenCard] = []
    /// Nil until it was asked for.
    public private(set) var mode: ApprovalMode?
    public private(set) var connection = Connection.connecting
    private let client: PebbleClient
    private let path: [String]
    /// Seconds that only go forward, also when somebody sets the clock.
    private let time: () -> TimeInterval
    /// The user id.
    private let person: () async -> String?
    private var modeRequest = 0

    /// `node` is where the chat runs. A coordinator runs on the console: nil.
    public convenience init(client: PebbleClient, node: String?, id: String) {
        self.init(client: client, node: node, id: id) { ProcessInfo.processInfo.systemUptime }
    }

    init(
        client: PebbleClient, node: String?, id: String, time: @escaping () -> TimeInterval,
        person: (() async -> String?)? = nil
    ) {
        self.client = client
        self.time = time
        self.person = person ?? { await client.login?.userID }
        path = (node.map { ["node", $0] } ?? []) + ["v1", "api", "workstreams", id]
    }

    // MARK: Following

    /// Follows the chat until the task is cancelled or it cannot go on.
    /// For the `.task` of a view.
    public func run() async {
        var waits = Waits()
        // Opened again after pebble said that the chat is not open.
        var isSecondTry = false
        connection = .connecting
        while !Task.isCancelled {
            var problem: PebbleError
            do throws(PebbleError) {
                _ = try await client.data(path + ["open"], method: "POST")
                let end = try await follow(after: try await loadHistory()) {
                    waits.reset()
                    isSecondTry = false
                }
                guard let end else { continue }
                problem = end
            } catch { problem = error }
            if Task.isCancelled { return }
            if case .refused(status: 404, _) = problem, !isSecondTry {
                isSecondTry = true
                continue
            }
            if problem.isFinal {
                connection = .ended(problem)
                return
            }
            connection = .lost(problem)
            guard (try? await client.sleep(waits.delay())) != nil else { return }
        }
    }

    /// Returns why it ended. Nil: load the history and begin again.
    private func follow(after cursor: Int?, connected: () -> Void) async throws(PebbleError) -> PebbleError? {
        var (canGoOn, isAgain) = (cursor != nil, false)
        for await news in client.events(path + ["events"], after: cursor) {
            switch news {
            case .connected:
                // Without the id of an event to go on behind, pebble begins anew,
                // and does not say that something was missed.
                if isAgain, !canGoOn { return nil }
                isAgain = true
                connection = .connected
                connected()
            case .lost(let problem): connection = .lost(problem)
            case .ended(let problem): return problem
            case .event(let event):
                if event.id != nil { canGoOn = true }
                // Meanwhile the next events wait, so none of them gets lost.
                if chat.take(event) == .loadHistory { _ = try await loadHistory(isListening: true) }
            }
        }
        return .cancelled
    }

    /// Returns where the events go on.
    private func loadHistory(isListening: Bool = false) async throws(PebbleError) -> Int? {
        let history: JSONValue = try await client.json(path + ["history"], query: ["limit": "500"])
        // Another `run` may have begun, and have a newer one.
        if Task.isCancelled { throw .cancelled }
        chat.load(history, isListening: isListening)
        return history["cursor"]?.int
    }

    // MARK: Doing

    /// After an error the text belongs back into the box. With `mayHaveArrived`
    /// the person should look first, before sending it again.
    @discardableResult
    public func send(_ text: String) async throws -> Sent {
        guard !chat.isSending else { throw Problem.busy }
        // As pebble does it, so that it is found again in the history.
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        chat.send(text)
        do {
            let answer: JSONValue = try await client.json(path + ["send"], method: "POST", json: ["message": text])
            // HTTP 200 also for what did not work: only `status` counts.
            switch answer["status"]?.string {
            case "ok":
                chat.confirmSent()
                return .working
            case "queued":
                chat.queueSent(answer["msg_id"]?.string, text, isParked: answer["deferred"]?.bool == true)
                return .queued
            case "queue_full": throw Problem.queueFull
            case "busy", "attachments_busy", "cross_user_interjection": throw Problem.busy
            default: throw PebbleError.notPebble
            }
        } catch {
            var hasAnswer = error is Problem
            if case PebbleError.refused = error { hasAnswer = true }
            // No answer, but a turn has begun or the history has it: it did arrive.
            if !hasAnswer, chat.sending == nil {
                chat.confirmSent()
                return .working
            }
            // A clear no counts, whatever the events looked like.
            chat.takeBackSent()
            if case PebbleError.refused(status: 409, _) = error { throw Problem.busy }
            throw error
        }
    }

    /// Takes a message back that still waits. False if pebble has begun with it.
    public func takeBack(_ queued: Chat.Queued) async throws -> Bool {
        let answer: JSONValue = try await client.json(path + ["send"], method: "DELETE", json: ["msg_id": queued.id])
        chat.unqueue(queued.id)
        return answer["status"]?.string == "removed"
    }

    /// Gives back the messages that were still waiting: pebble drops them, and
    /// they belong back into the box. `force` when it does not stop by itself.
    public func stop(force: Bool = false) async throws -> [String] {
        let answer: JSONValue = try await client.json(path + ["cancel"], method: "POST", json: ["force": force])
        guard let count = answer["dropped"]?["queued_messages"]?["count"]?.int, count > 0 else { return [] }
        return chat.dropQueued()
    }

    /// Answers the last message once more.
    public func retry() async throws { try await change("retry", [:]) }

    /// Goes back behind the last `turns` messages.
    public func rewind(turns: Int) async throws { try await change("rewind", ["turns": turns]) }

    /// The chat itself changes when the event about it comes.
    private func change(_ what: String, _ body: [String: Int]) async throws {
        let answer: JSONValue = try await client.json(path + [what], method: "POST", json: body)
        if answer["status"]?.string == "busy" { throw Problem.busy }
    }

    // MARK: Approving

    private func updateCards() {
        cards = chat.cards.map { new in
            guard var card = cards.first(where: { $0.id == new.id }) else { return OpenCard(new) }
            let wasShown = card.shownAt != nil
            card.update(new)
            // It asks for something else now: the time to read starts again.
            if wasShown, card.shownAt == nil { card.shownAt = time() }
            return card
        }
    }

    /// The view says when a card comes on the screen, and again when it moves to
    /// another place there: a click that was on its way must not hit it.
    public func appeared(_ card: OpenCard.ID) {
        change(card) { $0.shownAt = time() }
    }

    /// The view says when the text of an item was on the screen to its end.
    /// Give the text that was shown, so that it counts only for that one.
    public func showedAll(_ text: String, of item: Int, in card: OpenCard.ID) {
        change(card) {
            guard $0.card.items.indices.contains(item), $0.card.items[item].text == text else { return }
            $0.shown.insert(item)
        }
    }

    /// Returns when pebble has confirmed it. Throws an `Obstacle` if it may not
    /// be, and then nothing was sent.
    public func answer(_ id: OpenCard.ID, _ decision: Decision, note: String = "", press: Press) async throws {
        // Right now, before anything waits: this is the card that was pressed.
        guard let card = cards.first(where: { $0.id == id }) else { throw Obstacle.gone }
        let pressed = time()
        let person = await person()
        guard let now = cards.first(where: { $0.id == id }), now.card.asksTheSame(as: card.card) else {
            throw Obstacle.gone
        }
        if let obstacle = now.obstacle(to: decision, by: person, press, at: pressed) { throw obstacle }
        change(id) { $0.phase = .sending }
        do {
            let body: JSONValue = .object([
                "approved": .bool(decision != .no), "always": .bool(decision == .always),
                "feedback": note.isEmpty ? .null : .string(note), "cycle_id": .string(id),
            ])
            let answer = JSONValue(try await client.fetch(path + ["approve"], method: "POST", json: body))
            // Null: pebble took it, but nothing was waiting.
            guard answer?["status"]?.string == "ok", answer?["cycle_id"]?.string == id else { throw Obstacle.gone }
            change(id) { $0.phase = .answered }
        } catch {
            change(id) { $0.phase = .open }
            switch error {
            case PebbleError.refused(status: 409, _): throw Obstacle.gone
            case PebbleError.refused(status: 403, _): throw Obstacle.notYours
            default: throw error
            }
        }
    }

    private func change(_ id: OpenCard.ID, _ change: (inout OpenCard) -> Void) {
        guard let place = cards.firstIndex(where: { $0.id == id }) else { return }
        change(&cards[place])
    }

    /// Asks pebble how this chat approves. Pebble does not tell by itself, so a
    /// view asks again every 15 seconds.
    public func refreshMode() async {
        modeRequest += 1
        let mine = modeRequest
        let answer = try? await client.fetch(path + ["approval-mode"])
        // A newer question or a change is on its way.
        guard mine == modeRequest else { return }
        mode = answer.flatMap { JSONValue($0) }.map { ApprovalMode($0) } ?? .unknown
    }

    /// `hasConfirmed`: the person was asked whether full access is really meant.
    /// It counts for cards that are already waiting, too.
    public func setMode(_ kind: ApprovalMode.Kind, press: Press, hasConfirmed: Bool = false) async throws {
        // Back to asking is always possible.
        if kind != .ask {
            if press.isHeld { throw Obstacle.heldKey }
            if press.source == .software { throw Obstacle.notAPerson }
            if mode?.allowed.contains(kind) != true { throw Obstacle.notYours }
            if kind == .fullAccess, !hasConfirmed { throw Obstacle.tooEarly }
        }
        modeRequest += 1
        let mine = modeRequest
        do {
            let answer = JSONValue(
                try await client.fetch(path + ["approval-mode"], method: "POST", json: ["mode": kind.rawValue]))
            if mine == modeRequest { mode = answer.map { ApprovalMode($0) } ?? .unknown }
        } catch {
            // It may have changed or not. Show what pebble says, not what was wished.
            await refreshMode()
            throw error
        }
    }
}
