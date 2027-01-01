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

    public private(set) var chat = Chat()
    public private(set) var connection = Connection.connecting
    private let client: PebbleClient
    private let path: [String]

    /// `node` is where the chat runs. A coordinator runs on the console: nil.
    public init(client: PebbleClient, node: String?, id: String) {
        self.client = client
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
}
