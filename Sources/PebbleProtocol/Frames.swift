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

/// Largest frame pebble accepts.
public let maxFrameBytes = 8 * 1024 * 1024
/// Largest frame an app accepts: requests are small.
public let maxIncomingFrameBytes = 256 * 1024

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

    /// Reads a frame away from the main thread, so a bad one cannot hold up Stop.
    public static func read(_ text: String) async -> PebbleFrame { PebbleFrame(text) }

    public init(_ text: String, now: ContinuousClock.Instant = .now) {
        guard FrameLimits.allow(text), let json = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        else {
            self = .unknown(id: nil)
            return
        }
        // An empty id names no request.
        let id = json["id"]?.string.flatMap { $0.isEmpty ? nil : $0 }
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
                    id: id,
                    session: ChatSession(
                        id: chat, title: ChatSession.plainTitle(json["session"]?["title"]?.string ?? "")),
                    action: action, params: json["params"] ?? .object([:]),
                    deadline: now + .milliseconds(ms)))
        default: break
        }
    }
}

/// A cheap look at a frame before it is decoded.
enum FrameLimits {
    static let depth = 16
    static let values = 5_000

    static func allow(_ text: String) -> Bool {
        guard text.utf8.count <= maxIncomingFrameBytes else { return false }
        var depth = 0
        var values = 0
        var inString = false
        var escaped = false
        for byte in text.utf8 {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): inString = true
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
                values += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
            case UInt8(ascii: ","): values += 1
            default: break
            }
            if depth > Self.depth || values > Self.values { return false }
        }
        return true
    }
}

extension ChatSession {
    /// One short line without control and direction characters: a title is
    /// shown in questions, and must not be able to rewrite them.
    public static func plainTitle(_ title: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in title.unicodeScalars.prefix(1_000) {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator: scalars.append(" ")
            case .format, .privateUse, .surrogate, .unassigned: break
            default: scalars.append(scalar)
            }
        }
        let line = String(scalars).split(separator: " ").joined(separator: " ")
        return String(String.UnicodeScalarView(line.unicodeScalars.prefix(60)))
    }
}
