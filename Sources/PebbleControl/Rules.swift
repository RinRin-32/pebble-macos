import PebbleProtocol

enum Access: String { case allowed, ask, blocked }

public struct Permissions: Equatable, Sendable {
    public var screen: Bool
    public var accessibility: Bool

    public init(screen: Bool, accessibility: Bool) {
        self.screen = screen
        self.accessibility = accessibility
    }
}

/// Every decision about who may do what. No macOS calls in here.
/// Bundle ids are compared without case, as macOS does.
struct Rules {
    /// After a "no" the person is not asked again for this long.
    static let quiet = Duration.seconds(120)

    private(set) var settings = ControlSettings()
    private var once: [String: Set<String>] = [:]
    private var refused: [String: [String: ContinuousClock.Instant]] = [:]
    /// When a chat may ask for a touch in an app again.
    private var paused: [String: [String: ContinuousClock.Instant]] = [:]
    private var endings: [String: Int] = [:]
    private var switchedOff = 0

    /// Goes up with every Stop, `end` and switching off. What was seen or
    /// answered before that does not count any more, also after it is undone.
    func generation(chat: String) -> Int { switchedOff + endings[chat, default: 0] }

    /// Whatever the change takes away is also taken from one-time access.
    mutating func update(_ new: ControlSettings) {
        let removed = Self.lower(settings.allowed).subtracting(Self.lower(new.allowed))
        if settings.enabled, !new.enabled {
            switchedOff += 1
            once = [:]
        }
        for chat in new.stoppedChats.subtracting(settings.stoppedChats) { end(chat: chat) }
        for chat in once.keys { once[chat]?.subtract(removed.union(Self.lower(new.blocked))) }
        settings = new
    }

    func access(_ app: String, chat: String) -> Access {
        let id = app.lowercased()
        if BlockedApps.contains(id) || Self.lower(settings.blocked).contains(id) { return .blocked }
        return Self.lower(settings.allowed).contains(id) || once[chat, default: []].contains(id) ? .allowed : .ask
    }

    /// Whether routine steps may run without being approved in the chat.
    /// `onItsOwnApps` does not count yet: that needs the check of the signer.
    func isOnItsOwn(_ app: String, chat: String) -> Bool {
        access(app, chat: chat) == .allowed
            && settings.onItsOwn.contains { $0.chat == chat && $0.app.lowercased() == app.lowercased() }
    }

    /// Whether this chat may do anything at all now.
    func check(chat: String, locked: Bool) throws {
        if !settings.enabled { throw DeviceError(.off, "Computer use is switched off on the Mac.") }
        if settings.stoppedChats.contains(chat) {
            throw DeviceError(.stopped, "The person pressed Stop. Only they can allow this chat again, on the Mac.")
        }
        if locked { throw DeviceError(.locked, "The screen is locked.") }
    }

    func check(permissions: Permissions, screenshot: Bool) throws {
        if !permissions.accessibility {
            throw DeviceError(.permission, "Pebble needs Accessibility in System Settings on the Mac.")
        }
        if screenshot, !permissions.screen {
            throw DeviceError(.permission, "Pebble needs Screen Recording in System Settings on the Mac.")
        }
    }

    /// Whether the chat may use this app now. "Not asked yet" is a no.
    func check(chat: String, app: String) throws {
        switch access(app, chat: chat) {
        case .allowed: return
        case .blocked: throw DeviceError(.blocked, "This app can never be used.")
        case .ask: throw DeviceError(.denied, "The person did not allow this app.")
        }
    }

    /// Whether to put the question to the person now.
    func shouldAsk(chat: String, app: String, now: ContinuousClock.Instant = .now) -> Bool {
        guard access(app, chat: chat) == .ask else { return false }
        guard let until = refused[chat]?[app.lowercased()] else { return true }
        return now >= until
    }

    /// Whether the person may be asked for a touch now. After a "no", or no
    /// answer, not for a while: nobody should be worn down into a "yes".
    func mayAskForTouch(chat: String, app: String, now: ContinuousClock.Instant = .now) -> Bool {
        paused[chat]?[app.lowercased()].map { now >= $0 } ?? true
    }

    mutating func touchRefused(chat: String, app: String, now: ContinuousClock.Instant = .now) {
        paused[chat, default: [:]][app.lowercased()] = now + Self.quiet
    }

    /// `always` needs nothing here: it arrives through `update`.
    mutating func record(
        _ answer: AccessAnswer, chat: String, app: String, now: ContinuousClock.Instant = .now
    ) {
        switch answer {
        case .always: break
        case .once: once[chat, default: []].insert(app.lowercased())
        case .no: refused[chat, default: [:]][app.lowercased()] = now + Self.quiet
        }
    }

    /// A recent "no" stays, so a chat cannot end and ask again at once.
    mutating func end(chat: String) {
        once[chat] = nil
        endings[chat, default: 0] += 1
    }

    private static func lower(_ ids: Set<String>) -> Set<String> { Set(ids.map { $0.lowercased() }) }
}
