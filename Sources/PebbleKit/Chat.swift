import Foundation
import PebbleProtocol

/// What a chat shows. Events of pebble go in, one at a time, and this changes.
/// It asks for nothing itself, so recorded streams can test it.
public struct Chat: Equatable, Sendable {
    public enum Activity: String, Sendable { case idle, thinking, running, attention, error }

    /// One thing in the chat, from top to bottom.
    public struct Entry: Identifiable, Equatable, Sendable {
        public enum Content: Equatable, Sendable {
            case message(String)
            case answer(Answer)
            case step(Step)
            case note(Note, String)
        }
        /// It stays the same when the history is loaded again, so a view keeps its place.
        public internal(set) var id: Int
        public internal(set) var content: Content
    }

    public struct Answer: Equatable, Sendable {
        public internal(set) var text = ""
        public internal(set) var reasoning = ""
        /// More is still to come.
        public internal(set) var isGrowing = false
    }

    /// Something a tool did, does or wants to do.
    public struct Step: Equatable, Sendable {
        public enum State: Sendable { case waiting, running, done, failed, refused }
        /// Names it for pebble.
        public let call: String
        public internal(set) var tool: String
        public internal(set) var title: String
        public internal(set) var state: State
        public internal(set) var output = ""
        /// Why pebble warns about the output.
        public internal(set) var warning: String?
        /// The step of the agent that this one belongs to.
        public internal(set) var parent: String?
    }

    public enum Note: Sendable {
        case info, error
        /// Told to the model, not by the person.
        case system
        /// Something pebble sent that this version does not know. Never left out silently.
        case unknown
    }

    /// Waits until pebble has time for it.
    public struct Queued: Identifiable, Equatable, Sendable {
        public let id: String
        public let text: String
    }

    /// What has to be done after an event.
    enum Next: Equatable { case goOn, loadHistory }

    public private(set) var entries: [Entry] = []
    public private(set) var activity = Activity.idle
    /// Asked to stop, but not done yet. If it stays so, stop with force.
    public private(set) var isStopping = false
    /// Pebble waits for an answer to these. There can be several at once.
    public private(set) var cards: [Card] = []
    public private(set) var queued: [Queued] = []
    /// On its way to pebble.
    public private(set) var sending: String?
    public private(set) var model: String?
    /// How full the model's memory is, 0 to 1.
    public private(set) var fullness: Double?

    /// The entry the answer is being written in.
    private var writing: Int?
    /// Events up to this one are in the history that was loaded.
    private var included = -1
    private var hasGap = false
    private var hasLoaded = false
    private var nextID = 0
    /// Of an answer that the loaded history did not have yet.
    private var idOfUnfinished: Int?
    /// Cards from before a loss. Pebble names those that are still open right
    /// after `connected`, and then its state.
    private var unconfirmed: Set<String> = []

    public init() {}
    public var isBusy: Bool { ![.idle, .error].contains(activity) }

    // MARK: Events

    mutating func take(_ event: ServerEvent) -> Next {
        guard let data = JSONValue(event.data), let type = data["type"]?.string else {
            add(.note(.unknown, String(decoding: event.data.prefix(200), as: UTF8.self)))
            return .goOn
        }
        // The history has it already. Only what is no part of it still counts.
        if let id = event.id, id <= included, !["state_change", "approval_resolved"].contains(type) { return .goOn }

        let call = data["call_id"]?.string ?? ""
        switch type {
        case "content": write { $0.text += data["text"]?.string ?? "" }
        case "reasoning": write { $0.reasoning += data["text"]?.string ?? "" }
        case "in_progress_snapshot":
            // All of the answer so far. What we have can be longer already.
            let (text, reasoning) = (data["content"]?.string ?? "", data["reasoning"]?.string ?? "")
            if text.isEmpty && reasoning.isEmpty { break }
            write {
                if $0.text.count < text.count { $0.text = text }
                if $0.reasoning.count < reasoning.count { $0.reasoning = reasoning }
            }
        case "stream_end": endAnswer()

        case "turn_start":
            isStopping = false
            confirmSent()
        case "state_change": return change(to: data["state"]?.string ?? "")
        case "cancelled":
            endAnswer()
            isStopping = isBusy
        case "status":
            fullness = data["pct"]?.double.map { min(max($0 / 100, 0), 1) }

        case "tool_pending", "tool_info", "approve_request":
            let items = data["items"]?.array ?? []
            for item in items { show(item, in: type, parent: data["parent_call_id"]?.string) }
            if type == "approve_request" {
                let card = Card(data)
                unconfirmed.remove(card.id)
                if let old = cards.firstIndex(where: { $0.id == card.id }) {
                    cards[old] = card
                } else {
                    cards.append(card)
                }
            }
        case "approval_resolved": resolve(data)
        case "intent_verdict":
            for card in cards.indices { cards[card].judge(call, data) }
        case "tool_output_chunk":
            change(call) {
                $0.state = .running
                $0.output = String(($0.output + (data["chunk"]?.string ?? "")).suffix(Self.longestLiveOutput))
            }
        case "tool_result":
            change(call, orAdd: data["name"]?.string ?? "") {
                $0.output = data["output"]?.words ?? ""
                if $0.state != .refused { $0.state = data["is_error"]?.bool == true ? .failed : .done }
            }
        case "output_warning":
            if data["risk_level"]?.string != "none" {
                change(call) { $0.warning = data["reasoning"]?.string ?? data["risk_level"]?.string ?? "" }
            }

        case "message_queued": queue(data["msg_id"]?.string, data["message"]?.string ?? "")
        case "message_dispatched":
            // Folded into the running turn: then it comes as a `system_turn`.
            if data["folded"]?.bool != true, let place = queued.firstIndex(where: { $0.id == data["msg_id"]?.string }) {
                add(.message(queued.remove(at: place).text))
            }
        case "system_turn": addSystem(data)

        case "info": add(.note(.info, data["message"]?.string ?? ""))
        case "error", "busy_error": add(.note(.error, data["message"]?.string ?? ""))
        case "compaction":
            if data["phase"]?.string == "end", data["superseded"]?.bool != true {
                if data["ok"]?.bool == true {
                    add(.note(.info, "Older messages were summarised to make room."))
                } else if let message = data["message"]?.string {
                    add(.note(.info, message))
                }
            }

        case "connected":
            model = data["model_alias"]?.string ?? data["model"]?.string
            unconfirmed = Set(cards.map(\.id))
        case "clear_ui":
            // What is shown stays until the history takes its place.
            (cards, writing) = ([], nil)
            return .loadHistory
        case "replay_truncated":
            // Loading now would tear the answer that is being written.
            if writing == nil { return .loadHistory }
            hasGap = true

        // Told by other events too, or not shown in a chat.
        case "thinking_start", "thinking_stop", "turn_end", "step_timing", "computer_view", "stream_overflow": break
        case _ where type.hasPrefix("child_ws_"): break
        default: add(.note(.unknown, type))
        }
        return .goOn
    }

    /// Output that is still running keeps its end. The whole comes with the result.
    static let longestLiveOutput = 20_000

    private mutating func change(to state: String) -> Next {
        guard let new = Activity(rawValue: state) else {
            add(.note(.unknown, "state \(state)"))
            return .goOn
        }
        activity = new
        cards.removeAll { unconfirmed.contains($0.id) }
        unconfirmed = []
        if isBusy { return .goOn }
        endAnswer()
        (isStopping, cards) = (false, [])
        // What was missed, or a queued message that went into the turn unseen.
        guard hasGap || !queued.isEmpty else { return .goOn }
        (hasGap, queued) = (false, [])
        return .loadHistory
    }

    // MARK: What the person does

    mutating func send(_ text: String) { sending = text }
    /// It did not go out.
    @discardableResult
    mutating func takeBackSent() -> String? {
        defer { sending = nil }
        return sending
    }
    /// Pebble has it, and works on it.
    mutating func confirmSent() {
        guard let text = takeBackSent() else { return }
        add(.message(text))
    }
    /// Pebble has it, and works on it later. The event and the answer both say so.
    mutating func queue(_ id: String?, _ text: String) {
        if sending == text { sending = nil }
        guard let id, !queued.contains(where: { $0.id == id }) else { return }
        queued.append(Queued(id: id, text: text))
    }
    mutating func unqueue(_ id: String) { queued.removeAll { $0.id == id } }
    /// Stopping drops them. They are given back, so nothing typed is lost.
    mutating func dropQueued() -> [String] {
        defer { queued = [] }
        return queued.map(\.text)
    }

    // MARK: History

    /// Everything so far, instead of what is shown. `isListening`: the events go
    /// on from now, and not from the cursor of this history.
    mutating func load(_ history: JSONValue, isListening: Bool = false) {
        let (before, unfinished) = (entries, writing.map { entries[$0].id })
        (entries, writing, included) = ([], nil, -1)
        defer {
            keepIDs(of: before)
            idOfUnfinished = entries.contains { $0.id == unfinished } ? nil : unfinished
            // Pebble had it already, and the answer to `send` is still on its way.
            if let sending, hasLoaded, count(sending, in: entries) > count(sending, in: before) { takeBackSent() }
            hasLoaded = true
        }
        if history["cursor"]?.int != nil {
            // Pebble gives one only when no card is open. It leaves out the turn
            // that is running, because the events after the cursor have it.
            cards = []
            if isListening { hasGap = true }
        }
        for row in history["messages"]?.array ?? [] {
            included = max(included, row["event_id"]?.int ?? -1)
            let text = row["content"]?.words ?? ""
            if row["source"]?.string != nil {
                addSystem(row)
                continue
            }
            switch row["role"]?.string {
            case "user": add(.message(text))
            case "assistant":
                let reasoning = row["reasoning"]?.string ?? ""
                if !text.isEmpty || !reasoning.isEmpty { add(.answer(Answer(text: text, reasoning: reasoning))) }
                for tool in row["tool_calls"]?.array ?? [] {
                    let name = tool["name"]?.string ?? ""
                    add(
                        .step(
                            Step(
                                call: tool["id"]?.string ?? "", tool: name,
                                title: "\(name) \(tool["arguments"]?.string ?? "")",
                                state: row["pending"]?.bool == true ? .waiting : .running)))
                }
            case "tool":
                change(row["tool_call_id"]?.string ?? "", orAdd: "") {
                    $0.output = text
                    $0.state =
                        row["denied"]?.bool == true ? .refused : row["is_error"]?.bool == true ? .failed : .done
                }
            case "system": add(.note(.system, text))
            case let role: add(.note(.unknown, "\(role ?? "?"): \(text)"))
            }
        }
    }

    // MARK: Entries

    private mutating func add(_ content: Entry.Content) {
        entries.append(Entry(id: nextID, content: content))
        nextID += 1
    }

    private func count(_ message: String, in entries: [Entry]) -> Int {
        entries.count { $0.content == .message(message) }
    }

    /// What was there before keeps its id. Pebble's own ids do not help: live
    /// entries have none, and several rows of the history can share one.
    private mutating func keepIDs(of before: [Entry]) {
        // The history has at most 500 rows. More would only cost time.
        let before = before.suffix(1000).map { $0 }
        var (gone, new) = (Set<Int>(), Set<Int>())
        for change in entries.difference(from: before, by: { $0.content.isSame(as: $1.content) }) {
            switch change {
            case .remove(let place, _, _): gone.insert(place)
            case .insert(let place, _, _): new.insert(place)
            }
        }
        let pairs = zip(
            before.indices.filter { !gone.contains($0) }, entries.indices.filter { !new.contains($0) })
        for (old, now) in pairs { entries[now].id = before[old].id }
    }

    private mutating func write(_ change: (inout Answer) -> Void) {
        let place = writing ?? entries.count
        if writing == nil {
            add(.answer(Answer(isGrowing: true)))
            if let id = idOfUnfinished { (entries[place].id, idOfUnfinished) = (id, nil) }
        }
        guard case .answer(var answer) = entries[place].content else { return }
        change(&answer)
        entries[place].content = .answer(answer)
        writing = place
    }

    private mutating func endAnswer() {
        guard let place = writing, case .answer(var answer) = entries[place].content else { return }
        answer.isGrowing = false
        entries[place].content = .answer(answer)
        writing = nil
    }

    /// Changes a step. `orAdd` is the tool's name for one that was not seen before.
    private mutating func change(_ call: String, orAdd tool: String? = nil, _ change: (inout Step) -> Void) {
        for place in entries.indices.reversed() {
            guard case .step(var step) = entries[place].content, step.call == call else { continue }
            change(&step)
            entries[place].content = .step(step)
            return
        }
        guard let tool else { return }
        var step = Step(call: call, tool: tool, title: tool, state: .running)
        change(&step)
        add(.step(step))
    }

    private mutating func show(_ item: JSONValue, in type: String, parent: String?) {
        endAnswer()
        let error = item["error"]?.string
        change(item["call_id"]?.string ?? "", orAdd: item["func_name"]?.string ?? "") {
            $0.title = item["header"]?.string ?? $0.title
            $0.parent = item["parent_call_id"]?.string ?? parent ?? $0.parent
            if let error {
                ($0.state, $0.output) = (.failed, error)
            } else {
                $0.state = type == "tool_info" || item["auto_approved"]?.bool == true ? .running : .waiting
            }
        }
    }

    private mutating func resolve(_ data: JSONValue) {
        let cycle = data["cycle_id"]?.string
        cards.removeAll { $0.id == cycle }
        for call in data["call_ids"]?.array ?? [] {
            change(call.string ?? "") {
                // An answer that comes again after a reconnect changes nothing.
                if $0.state == .waiting { $0.state = data["approved"]?.bool == true ? .running : .refused }
            }
        }
    }

    private mutating func addSystem(_ data: JSONValue) {
        // Written by the person while pebble was working.
        if data["source"]?.string == "user_interjection", let text = data["meta"]?["message"]?.string {
            if let place = queued.firstIndex(where: { $0.text == text }) { queued.remove(at: place) }
            add(.message(text))
        } else {
            add(.note(.system, data["content"]?.words ?? ""))
        }
    }
}

extension Chat.Entry.Content {
    /// The same thing, perhaps further on: an answer grows, a step gets its output.
    fileprivate func isSame(as other: Self) -> Bool {
        switch (self, other) {
        case (.step(let one), .step(let two)): !one.call.isEmpty && one.call == two.call
        case (.answer(let one), .answer(let two)):
            if one.text.isEmpty || two.text.isEmpty {
                one.text == two.text && one.reasoning.isSameStart(as: two.reasoning)
            } else {
                one.text.isSameStart(as: two.text)
            }
        default: self == other
        }
    }
}

extension String {
    fileprivate func isSameStart(as other: String) -> Bool { hasPrefix(other) || other.hasPrefix(self) }
}
