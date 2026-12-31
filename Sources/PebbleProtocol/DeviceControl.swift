/// What the app (window, menu bar, connection) needs from `PebbleControl`
/// (rules, screen, input). The app hands over one request at a time, in order.
public protocol DeviceControl: Sendable {
    /// Called on start and on every change, Stop included. When this returns,
    /// the new settings hold: no further event is sent that they forbid, also
    /// not by a request already running. Switching off, or stopping a chat,
    /// also ends the chat's one-time access.
    func update(_ settings: ControlSettings)

    /// Carries out one request. The task is cancelled on Stop, `cancel` and
    /// timeout; return soon after, the next request waits for it.
    /// `end` also comes from the app itself when the connection is lost.
    func handle(_ request: DeviceRequest) async -> Result<JSONValue, DeviceError>
}

/// Asks the person whether a chat may use an app. The app shows the question;
/// no answer, or a cancelled task, is `no`. After `always` the app has already
/// called `update` with the new list.
public typealias AskAccess = @Sendable (AppInfo, ChatSession) async -> AccessAnswer

public enum AccessAnswer: Sendable { case once, always, no }

public struct AppInfo: Codable, Sendable, Hashable {
    public var bundleID: String
    public var name: String
    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

public struct ControlSettings: Sendable, Equatable {
    public var enabled: Bool
    /// Bundle ids allowed with "Always". `BlockedApps` and `blocked` win.
    public var allowed: Set<String>
    /// Bundle ids the person blocked, on top of `BlockedApps`.
    public var blocked: Set<String>
    /// Ids of chats stopped until the person allows them again.
    public var stoppedChats: Set<String>
    /// Origin of the configured pebble (`https://host[:port]`, lowercase, no
    /// default port). A browser window showing it is `blocked`: an agent could
    /// approve its own requests there.
    public var pebbleOrigin: String?

    public init(
        enabled: Bool = false, allowed: Set<String> = [], blocked: Set<String> = [],
        stoppedChats: Set<String> = [], pebbleOrigin: String? = nil
    ) {
        self.enabled = enabled
        self.allowed = allowed
        self.blocked = blocked
        self.stoppedChats = stoppedChats
        self.pebbleOrigin = pebbleOrigin
    }
}

public struct ChatSession: Codable, Sendable, Hashable {
    public var id: String
    public var title: String
    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

public struct DeviceRequest: Sendable, Equatable {
    public var id: String
    public var session: ChatSession
    public var action: Action
    public var params: JSONValue
    /// When pebble stops waiting. The app answers `timeout` then.
    public var deadline: ContinuousClock.Instant

    public init(
        id: String, session: ChatSession, action: Action, params: JSONValue = .object([:]),
        deadline: ContinuousClock.Instant
    ) {
        self.id = id
        self.session = session
        self.action = action
        self.params = params
        self.deadline = deadline
    }
}

public struct DeviceError: Error, Codable, Sendable, Equatable {
    public var code: ErrorCode
    public var message: String
    public init(_ code: ErrorCode, _ message: String) {
        self.code = code
        self.message = message
    }
}
