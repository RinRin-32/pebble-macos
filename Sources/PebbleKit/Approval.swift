import Foundation

/// What the person says to a card.
public enum Decision: Sendable { case once, always, no }

/// A click or a key on one of the card's buttons. Only the app's own views make
/// one: never a notification, a shortcut, Siri, a link or a script.
public struct Press: Equatable, Sendable {
    public enum Source: Sendable {
        /// Mouse, trackpad, keyboard, touch.
        case person
        /// VoiceOver or the like is on and pressed the button for the person.
        case assistant
        /// A program made it, or nobody knows who did.
        case software
    }
    public let source: Source
    /// The key was still down from before.
    public let isHeld: Bool

    public init(source: Source, isHeld: Bool = false) {
        self.source = source
        self.isHeld = isHeld
    }
}

/// Why a card cannot be answered like that.
public enum Obstacle: Error, Equatable, Sendable {
    /// Nobody can have read it yet.
    case tooEarly
    case heldKey
    case notAPerson
    /// Not all of the text has been on the screen.
    case notAllShown
    /// It has something this version does not know. It can be refused, or
    /// answered on the web page.
    case unknownKind
    /// Only somebody else may allow it.
    case notYours
    /// Each of these is asked every time.
    case noAlways
    /// An answer is on its way, or pebble has it already.
    case answered
    /// Pebble does not wait for this one any more.
    case gone
}

/// A card on the screen, with what it takes to answer it.
public struct OpenCard: Identifiable, Equatable, Sendable {
    enum Phase: Equatable { case open, sending, answered }

    /// Nobody reads faster. A click just before was meant for something else.
    static let readingTime: TimeInterval = 0.6

    public internal(set) var card: Card
    var phase = Phase.open
    /// Since when it is on the screen at this place.
    var shownAt: TimeInterval?
    /// The items whose text was on the screen to the end.
    var shown: Set<Int> = []

    init(_ card: Card) { self.card = card }
    public var id: String { card.id }
    /// An answer is on its way. "Approved" may be shown only when pebble says so.
    public var isSending: Bool { phase == .sending }

    /// The tools "always" would allow from now on. Empty: there is no "always".
    public var alwaysLabels: [String] {
        // Only for what is known to be whole.
        guard card.asked.allSatisfy(\.isComplete) else { return [] }
        var labels: [String] = []
        for item in card.asked where !item.isAskedEveryTime && !item.label.hasPrefix("__") {
            if !item.label.isEmpty, !labels.contains(item.label) { labels.append(item.label) }
        }
        return labels
    }

    /// For showing a button as off, and saying why. `person` is the user id.
    public func obstacle(to decision: Decision, by person: String?) -> Obstacle? {
        if phase != .open { return .answered }
        // Without its name, pebble would take the answer for the oldest card.
        if card.id.isEmpty { return .unknownKind }
        // A no is always possible: nothing happens then.
        if decision == .no { return nil }
        if !card.canBeApproved { return .unknownKind }
        if card.asked.contains(where: { $0.approver != nil && $0.approver != person }) { return .notYours }
        if decision == .always, alwaysLabels.isEmpty { return .noAlways }
        if !shown.isSuperset(of: card.items.indices) { return .notAllShown }
        return nil
    }

    /// The same for a press at this moment.
    func obstacle(to decision: Decision, by person: String?, _ press: Press, at time: TimeInterval) -> Obstacle? {
        if press.isHeld { return .heldKey }
        guard let shownAt, time - shownAt >= Self.readingTime else { return .tooEarly }
        if decision != .no, press.source == .software { return .notAPerson }
        return obstacle(to: decision, by: person)
    }

    /// Pebble sent it again, after a reconnect or with the judge's opinion. If it
    /// asks for something else now, everything read before does not count.
    mutating func update(_ new: Card) {
        if !card.asksTheSame(as: new) { self = OpenCard(new) }
        card = new
    }
}

extension Card {
    /// Without those that pebble does not wait for.
    var asked: [Item] { items.filter { $0.isAsked && $0.error == nil } }

    /// Whether all of it is known, so that a yes means what is on the screen.
    var canBeApproved: Bool {
        isUnderstood && !id.isEmpty && !asked.isEmpty
            && items.allSatisfy { $0.isUnderstood && !$0.call.isEmpty && !$0.tool.isEmpty && !$0.title.isEmpty }
    }

    func asksTheSame(as other: Card) -> Bool {
        func plain(_ card: Card) -> [Item] {
            card.items.map {
                var item = $0
                (item.verdict, item.rulesRisk) = (nil, nil)
                return item
            }
        }
        return id == other.id && plain(self) == plain(other)
    }
}

extension Card.Item {
    /// What the person approves: everything, with hidden characters made visible.
    /// Credentials stay in it. A mark in their place could hide a command.
    public var text: String {
        let title = title.showingHidden
        return details.isEmpty ? title : title + "\n" + details.showingHidden
    }
}

extension String {
    /// Colours for a terminal are left out. Everything else that would not be
    /// seen, or would change the order on the screen, is written as its number:
    /// the text must not look like something else than what runs.
    public var showingHidden: String {
        var result = String.UnicodeScalarView()
        for one in replacing(/\u{1B}\[[0-9;]{0,8}m/, with: "").unicodeScalars {
            let isHidden =
                switch one.properties.generalCategory {
                case .control: one != "\n" && one != "\t"
                case .format, .lineSeparator, .paragraphSeparator, .surrogate, .unassigned, .privateUse: true
                case .spaceSeparator: one != " "
                default: one.properties.isDefaultIgnorableCodePoint && one != "\u{FE0F}"
                }
            if isHidden {
                result.append(contentsOf: "⟨\(String(one.value, radix: 16, uppercase: true))⟩".unicodeScalars)
            } else {
                result.append(one)
            }
        }
        return String(result)
    }
}
