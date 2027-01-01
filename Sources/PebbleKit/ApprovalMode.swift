import PebbleProtocol

/// How a chat gets its approvals. Pebble has the only copy: another device can
/// change it at any time, and pebble sends no event for it.
public struct ApprovalMode: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case ask, auto
        case fullAccess = "full_access"
        /// Made so when the chat was created.
        case neverAsks
        /// Could not be read. It may be approving everything.
        case unknown

        /// More could run without a question. Not known is the worst.
        public func asksLess(than other: Kind) -> Bool {
            let order: [Kind] = [.ask, .auto, .fullAccess, .neverAsks, .unknown]
            return order.firstIndex(of: self)! > order.firstIndex(of: other)!
        }
    }
    public let kind: Kind
    /// What this person may change it to.
    public let allowed: [Kind]
    /// Without the judge, "auto" asks like "ask".
    public let hasJudge: Bool

    static let unknown = ApprovalMode(kind: .unknown, allowed: [], hasJudge: false)

    /// Things can run without anybody being asked: this needs a banner that stays.
    public var needsBanner: Bool { ![.ask, .auto].contains(kind) }

    init(kind: Kind, allowed: [Kind], hasJudge: Bool) {
        self.kind = kind
        self.allowed = allowed
        self.hasJudge = hasJudge
    }

    init(_ data: JSONValue) {
        let kind = data["mode"]?.string.flatMap(Kind.init) ?? .unknown
        guard data["ok"]?.bool == true, kind != .unknown else {
            self = .unknown
            return
        }
        let neverAsks = data["never_asks"]?.bool == true
        self.kind = neverAsks ? .neverAsks : kind
        allowed = neverAsks ? [] : (data["allowed"]?.array ?? []).compactMap { $0.string.flatMap(Kind.init) }
        hasJudge = data["judge"]?.bool == true
    }
}
