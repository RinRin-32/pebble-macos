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

/// Asks the person to approve one sensitive action with Touch ID, see
/// docs/APPROVALS.md. True approves this action, once: check everything again
/// before the event, and drop the approval after 60 seconds. No answer, or a
/// cancelled task, is false.
public typealias Authorize = @Sendable (SensitiveAction, ChatSession) async -> Bool

/// What is about to happen, as the app itself sees it.
public struct SensitiveAction: Sendable, Equatable {
    public var app: AppInfo
    /// Title of the window.
    public var window: String
    /// In our words, from the element on the screen: `Click “Send”`.
    public var summary: String
    /// Text that will be typed, in full.
    public var text: String?
    /// Why pebble finds it sensitive. Shown as pebble's words.
    public var pebbleReason: String?

    public init(app: AppInfo, window: String, summary: String, text: String? = nil, pebbleReason: String? = nil) {
        self.app = app
        self.window = window
        self.summary = summary
        self.text = text
        self.pebbleReason = pebbleReason
    }
}

/// One chat may do routine things in one app without asking each time.
public struct OnItsOwn: Sendable, Hashable {
    public var chat: String
    public var app: String
    public init(chat: String, app: String) {
        self.chat = chat
        self.app = app
    }
}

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
    /// Confirmed with Touch ID, and gone when the chat ends or is stopped.
    public var onItsOwn: Set<OnItsOwn>
    /// Bundle ids set to "Allowed, on its own" in Settings, for every chat.
    /// Also in `allowed`. Empty from Stop until computer use is switched on again.
    public var onItsOwnApps: Set<String>
    /// Who signed each app in `allowed`, from `AppSigner`. An app whose signer
    /// is another one now, or not in here, is asked about like a new one.
    public var signers: [String: String]

    public init(
        enabled: Bool = false, allowed: Set<String> = [], blocked: Set<String> = [],
        stoppedChats: Set<String> = [], pebbleOrigin: String? = nil,
        onItsOwn: Set<OnItsOwn> = [], onItsOwnApps: Set<String> = [], signers: [String: String] = [:]
    ) {
        self.enabled = enabled
        self.allowed = allowed
        self.blocked = blocked
        self.stoppedChats = stoppedChats
        self.pebbleOrigin = pebbleOrigin
        self.onItsOwn = onItsOwn
        self.onItsOwnApps = onItsOwnApps
        self.signers = signers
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
