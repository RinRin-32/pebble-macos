import Foundation

public enum Platform: String, Sendable { case macos, ios }

public struct DeviceStatus: Sendable, Equatable {
    public var enabled: Bool
    public var capabilities: [String]
    public var permissions: [String: Bool]
    /// Whether the device can ask with Touch ID, see docs/APPROVALS.md.
    public var approves: Bool
    public init(enabled: Bool, capabilities: [String], permissions: [String: Bool], approves: Bool = false) {
        self.enabled = enabled
        self.capabilities = capabilities
        self.permissions = permissions
        self.approves = approves
    }
}

/// Largest frame either side accepts.
public let maxFrameBytes = 8 * 1024 * 1024

/// What pebble says when it closes the connection.
public enum CloseCode: Int, Sendable {
    case replaced = 4000
    case loginEnded = 4001
    case disconnected = 4003
    case tooManyDevices = 4008
}

/// App to pebble.
public enum AppFrame: Sendable, Equatable {
    case hello(platform: Platform, deviceID: String, name: String, appVersion: String, status: DeviceStatus)
    case status(DeviceStatus)
    case result(id: String, Result<JSONValue, DeviceError>)
    case stopped(chat: String)

    public func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(JSONValue.object(fields)), as: UTF8.self)
    }

    private var fields: [String: JSONValue] {
        switch self {
        case .hello(let platform, let deviceID, let name, let appVersion, let status):
            [
                "type": .string("hello"), "protocol": .int(protocolVersion),
                "device_id": .string(deviceID), "name": .string(name),
                "app_version": .string(appVersion), "platform": .string(platform.rawValue),
            ].merging(Self.fields(status)) { a, _ in a }
        case .status(let status):
            Self.fields(status).merging(["type": .string("status")]) { a, _ in a }
        case .result(let id, .success(let data)):
            ["type": .string("result"), "id": .string(id), "ok": .bool(true), "data": data]
        case .result(let id, .failure(let error)):
            [
                "type": .string("result"), "id": .string(id), "ok": .bool(false),
                "error": .object([
                    "code": .string(error.code.rawValue), "message": .string(error.message),
                ]),
            ]
        case .stopped(let chat):
            ["type": .string("stopped"), "session": .string(chat)]
        }
    }

    private static func fields(_ status: DeviceStatus) -> [String: JSONValue] {
        var fields: [String: JSONValue] = [
            "enabled": .bool(status.enabled),
            "capabilities": .array(status.capabilities.map(JSONValue.string)),
            "permissions": .object(status.permissions.mapValues(JSONValue.bool)),
        ]
        if status.approves { fields["approves"] = .bool(true) }
        return fields
    }
}

/// Pebble to app.
public enum PebbleFrame: Sendable, Equatable {
    case welcome(version: Int)
    case request(DeviceRequest)
    case cancel(id: String)
    /// Answered with `unsupported` when it has an id.
    case unknown(id: String?)

    public init(_ text: String, now: ContinuousClock.Instant = .now) {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else {
            self = .unknown(id: nil)
            return
        }
        let id = json["id"]?.string
        self = .unknown(id: id)
        switch json["type"]?.string {
        case "welcome":
            if let version = json["protocol"]?.int { self = .welcome(version: version) }
        case "cancel":
            if let id { self = .cancel(id: id) }
        case "request":
            guard let id, let chat = json["session"]?["id"]?.string, !chat.isEmpty,
                let action = json["action"]?.string.flatMap(Action.init(rawValue:))
            else { return }
            let ms = min(max(json["timeout_ms"]?.int ?? 30_000, 0), 600_000)
            self = .request(
                DeviceRequest(
                    id: id, session: ChatSession(id: chat, title: json["session"]?["title"]?.string ?? ""),
                    action: action, params: json["params"] ?? .object([:]),
                    deadline: now + .milliseconds(ms)))
        default: break
        }
    }
}
