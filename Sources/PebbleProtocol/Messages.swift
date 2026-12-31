import Foundation

/// The wire format between this app and pebble. See docs/PROTOCOL.md; the two
/// must change together, and pebble's side with them.
public let protocolVersion = 1

public enum Action: String, Codable, Sendable, CaseIterable {
    case listApps = "list_apps"
    case observe, click, type, key, scroll, end

    /// Whether the action changes something in an app.
    public var acts: Bool {
        switch self {
        case .click, .type, .key, .scroll: true
        case .listApps, .observe, .end: false
        }
    }
}

public enum ErrorCode: String, Codable, Sendable {
    case off, stopped, locked, permission, blocked, denied, stale, timeout, unsupported, failed
}
