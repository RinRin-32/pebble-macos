import Foundation
import Observation
import PebbleProtocol

/// A chat in the list.
public struct ListedChat: Identifiable, Equatable, Sendable {
    public let id: String
    /// Where it ran last. `LiveChat` finds another place if that one is gone.
    public let node: String
    /// Runs on the console itself.
    public let isCoordinator: Bool
    public internal(set) var title: String
    public let project: String
    /// Who answers there, `chat` or `engineer` for example.
    public let persona: String
    public let updated: Date?
    /// Nil: not open on pebble.
    public internal(set) var activity: Chat.Activity?

    init?(_ data: JSONValue) {
        guard let id = data["ws_id"]?.string, !id.isEmpty else { return nil }
        self.id = id
        node = data["node_id"]?.string ?? ""
        isCoordinator = data["kind"]?.string == "coordinator"
        title = data["title"]?.string ?? ""
        project = data["project_id"]?.string ?? ""
        persona = data["persona"]?.string ?? ""
        // Without a time zone: it is UTC.
        updated = (data["updated"]?.string).flatMap { try? Date(String($0.prefix(19)) + "Z", strategy: .iso8601) }
    }

    init(id: String, node: String, isCoordinator: Bool, project: String, persona: String) {
        (self.id, self.node, self.isCoordinator) = (id, node, isCoordinator)
        (self.project, self.persona) = (project, persona)
        (title, updated) = ("", nil)
    }
}

/// The person's own chats, for the side menu.
@MainActor @Observable
public final class ChatList {
    public private(set) var pinned: [ListedChat] = []
    /// The newest 60 without the pinned ones. Pebble has no more in this list.
    public private(set) var recent: [ListedChat] = []
    public private(set) var connection = LiveChat.Connection.connecting

    private let client: PebbleClient
    /// Of every chat that is open on pebble, also those of others. Only those in
    /// the list are shown.
    private var activities: [String: Chat.Activity] = [:]
    /// Mine, but without a message yet: pebble lists them only after the first.
    private var new: Set<String> = []
    private var question = 0

    public init(client: PebbleClient) { self.client = client }

    /// Follows until the task is cancelled or it cannot go on. For the `.task` of a view.
    public func run() async {
        connection = .connecting
        for await news in client.events(["v1", "api", "cluster", "events"]) {
            if Task.isCancelled { return }
            switch news {
            case .connected: connection = .connected
            case .lost(let problem): connection = .lost(problem)
            case .ended(let problem): connection = .ended(problem)
            case .event(let event): await take(event)
            }
        }
    }

    private func take(_ event: ServerEvent) async {
        guard let data = JSONValue(event.data), let type = data["type"]?.string else { return }
        let id = data["ws_id"]?.string ?? ""
        switch type {
        case "snapshot":
            activities = [:]
            for chat in (data["nodes"]?.array ?? []).flatMap({ $0["workstreams"]?.array ?? [] }) {
                guard let id = chat["id"]?.string ?? chat["ws_id"]?.string else { continue }
                activities[id] = Chat.Activity(rawValue: chat["state"]?.string ?? "") ?? .idle
            }
            await refresh()
        case "cluster_state":
            activities[id] = Chat.Activity(rawValue: data["state"]?.string ?? "") ?? .idle
            if new.contains(id) { await refresh() } else { show() }
        case "ws_created":
            activities[id] = .idle
            // Made in another window or on the phone.
            if let person = await client.login?.userID, data["user_id"]?.string == person { new.insert(id) }
            show()
        case "ws_closed":
            activities[id] = nil
            show()
        case "ws_rename":
            guard let name = data["name"]?.string, !name.isEmpty else { return }
            for place in pinned.indices where pinned[place].id == id { pinned[place].title = name }
            for place in recent.indices where recent[place].id == id { recent[place].title = name }
        default: break
        }
    }

    /// Asks pebble again. If that fails, the old list stays.
    public func refresh() async {
        question += 1
        let mine = question
        guard let answer: JSONValue = try? await client.json(["v1", "api", "history"]), mine == question else { return }
        pinned = (answer["pinned"]?.array ?? []).compactMap(ListedChat.init)
        recent = (answer["recent"]?.array ?? []).compactMap(ListedChat.init)
        new.subtract((pinned + recent).map(\.id))
        show()
    }

    private func show() {
        for place in pinned.indices { pinned[place].activity = activities[pinned[place].id] }
        for place in recent.indices { recent[place].activity = activities[recent[place].id] }
    }

    public func pin(_ chat: ListedChat.ID, _ isPinned: Bool) async throws {
        _ = try await client.data(["v1", "api", "history", "pins", chat], method: isPinned ? "PUT" : "DELETE")
        await refresh()
    }

    // MARK: A new chat

    /// Makes an empty chat; then send the first message with `LiveChat`. Pebble
    /// would also take the message here, but cuts it after 4096 characters
    /// without saying so, and takes files only up to 4 MB.
    ///
    /// It is in the list after the first message. Call `refresh()` then: pebble's
    /// event about it can be late.
    ///
    /// It approves like pebble's setting says. Another mode only through `LiveChat`.
    /// Without a persona, pebble takes its usual one.
    public func make(
        model: String? = nil, project: String? = nil, persona: String? = nil, isCoordinator: Bool = false
    ) async throws -> ListedChat {
        let path = ["v1", "api"] + (isCoordinator ? [] : ["cluster"]) + ["workstreams", "new"]
        var body: [String: String] = [:]
        body["model"] = model
        body["project_id"] = project
        body["persona"] = persona
        let answer: JSONValue = try await client.json(path, method: "POST", json: body)
        guard let id = answer[isCoordinator ? "ws_id" : "correlation_id"]?.string, !id.isEmpty else {
            throw PebbleError.notPebble
        }
        new.insert(id)
        return ListedChat(
            id: id, node: answer["target_node"]?.string ?? "", isCoordinator: isCoordinator, project: project ?? "",
            persona: persona ?? "")
    }
}
