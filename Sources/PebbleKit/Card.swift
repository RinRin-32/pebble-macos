import Foundation
import PebbleProtocol

/// Pebble asks whether something may be done. As pebble sent it; what may be
/// pressed is decided elsewhere.
public struct Card: Identifiable, Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let call: String
        public let tool: String
        /// What it is about, in one line.
        public let title: String
        /// What would be done, with all lines.
        public let details: String
        /// What "always" would allow.
        public let label: String
        public let isAsked: Bool
        /// Title and details are known to be all that will run. If not, the card
        /// says so, and there is no "always".
        public let isComplete: Bool
        /// Nothing of the call is left out. An agent or a skill, for example, can still
        /// do more than that, so such an item is not complete. Only for the words.
        public let hasWholeText: Bool
        /// "Always" does not count for this one.
        public let isAskedEveryTime: Bool
        /// The only person who may answer, by user id.
        public let approver: String?
        public let error: String?
        /// Every field was one we know. A new one could change what a yes means.
        let isUnderstood: Bool
        /// Its risk is never below the one of pebble's fixed rules.
        public internal(set) var verdict: Verdict? {
            didSet { verdict?.raise(to: rulesRisk) }
        }
        /// The highest of all fixed rules that fit. The judge may find it milder.
        var rulesRisk: String?
    }

    /// What pebble's judge thinks of it.
    public struct Verdict: Equatable, Sendable {
        /// `low`, `medium`, `high` or `critical`.
        public private(set) var risk: String
        public let advice: String
        public let summary: String
        public let reasoning: String

        init?(_ data: JSONValue?) {
            guard let data, let risk = data["risk_level"]?.string else { return nil }
            self.risk = risk
            advice = data["recommendation"]?.string ?? ""
            summary = data["intent_summary"]?.string ?? ""
            reasoning = data["reasoning"]?.string ?? ""
            // The advice comes from one rule. Another one that fits can see more risk.
            raise(to: data["highest_risk"]?.string)
        }

        mutating func raise(to other: String?) {
            let order = ["low", "medium", "high", "critical"]
            func rank(_ risk: String) -> Int { order.firstIndex(of: risk) ?? -1 }
            if let other, rank(other) > rank(risk) { risk = other }
        }
    }

    /// Pebble's `complete` is about the call, not about what the call starts.
    /// These start work of their own, load a text that steers the chat, or send or
    /// set up what the card does not show. The mark does not tell us which tools do
    /// that: if pebble gets a new one of this kind, it has to be added here.
    private static let starting: Set = [
        "task_agent", "dispatch_agent", "skills", "use_prompt",
        "spawn_workstream", "spawn_batch", "send_to_workstream",
        "watch", "setup_env", "publish_work",
    ]
    /// Whole also without the field `complete`. Of `exact` pebble does not say that.
    private static let whole: Set = ["bash", "write_file", "edit_file"]

    /// Every field of the card itself was one we know, as with the items.
    let isUnderstood: Bool
    /// Names the card for pebble (`cycle_id`). Empty if pebble did not say.
    public let id: String
    public internal(set) var items: [Item]
    /// The judge is still at work.
    public internal(set) var isJudging: Bool

    init(_ data: JSONValue) {
        id = data["cycle_id"]?.string ?? ""
        isJudging = data["judge_pending"]?.bool == true
        if case .object(let fields) = data {
            let known: Set = [
                "type", "cycle_id", "items", "judge_pending", "parent_call_id", "ws_id", "_step", "_turn_id", "_ts",
            ]
            isUnderstood = known.isSuperset(of: fields.keys)
        } else {
            isUnderstood = false
        }
        items = (data["items"]?.array ?? []).map { item in
            let rules = Verdict(item["heuristic_verdict"])
            var verdict = Verdict(item["judge_verdict"]) ?? rules
            verdict?.raise(to: rules?.risk)
            let tool = item["func_name"]?.string ?? ""
            let hasWholeText = item["complete"]?.bool ?? Self.whole.contains(tool)
            return Item(
                call: item["call_id"]?.string ?? "", tool: tool,
                title: item["header"]?.string ?? "", details: item["preview"]?.string ?? "",
                label: item["approval_label"]?.string ?? "", isAsked: item["needs_approval"]?.bool ?? true,
                isComplete: hasWholeText && !Self.starting.contains(tool), hasWholeText: hasWholeText,
                isAskedEveryTime: item["every_time"]?.bool == true,
                approver: item["approver"]?.string, error: item["error"]?.string,
                isUnderstood: Self.isKnown(item),
                verdict: verdict, rulesRisk: rules?.risk)
        }
    }

    private static func isKnown(_ item: JSONValue) -> Bool {
        guard case .object(let fields) = item else { return false }
        return fields.allSatisfy { name, value in
            switch name {
            case "call_id", "header", "preview", "func_name", "approval_label", "parent_call_id",
                "auto_approve_reason", "approver":
                value.string != nil
            case "needs_approval", "every_time", "exact", "complete", "auto_approved": value.bool != nil
            case "error": value.string != nil || value == .null
            // Its value goes back to nobody, and the opinions of the judge decide nothing here.
            case "grant", "heuristic_verdict", "judge_verdict": true
            default: false
            }
        }
    }

    mutating func judge(_ call: String, _ data: JSONValue) {
        guard let place = items.firstIndex(where: { $0.call == call }), let verdict = Verdict(data) else { return }
        items[place].verdict = verdict
        isJudging = false
    }
}
