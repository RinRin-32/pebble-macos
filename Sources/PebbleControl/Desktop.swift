import Foundation
import PebbleProtocol

/// The Mac as the controller sees it. `MacDesktop` is the real one; tests use a fake.
public protocol Desktop: Sendable {
    /// The window that was looked at, with its process and elements.
    associatedtype Target: Sendable
    associatedtype Step: Sendable

    var isLocked: Bool { get }
    var permissions: Permissions { get }

    /// Browsers are never used, see `Browsers`.
    func isBrowser(_ bundleID: String) -> Bool
    func apps() async -> [InstalledApp]

    /// Whether this app is pebble, also under another name. Such an app is
    /// never used: an agent could approve its own requests in it.
    func isPebble(_ app: String) async -> Bool

    /// Who signed this app: the running one, or the one that would be opened.
    func signer(of app: String) async -> String?
    /// Who signed the process that was looked at.
    func signer(of target: Target) async -> String?

    /// Starts the app in the background, without a document, inside `gate`.
    /// Does not wait for its window. If it runs already, it gets the same
    /// message as from a click in the Dock, and shows a window if it has none.
    func open(_ app: String, gate: Gate) async throws

    /// `pebble` is the address whose page must never be used.
    func look(at app: String, screenshot: Bool, pebble: String?) async throws -> (View, Target)

    /// Checks that nothing changed since the look, and splits the act into
    /// steps that are each safe to stop after. Sends nothing. `note` tells
    /// pebble what may keep the act from working, `facts` what it would touch.
    func plan(_ act: Act, on target: Target) async throws -> Plan<Step>

    /// Checks process, window and page again, then sends the step inside
    /// `gate`, which refuses when the rules no longer allow it.
    func send(_ step: Step, to target: Target, gate: Gate) async throws
}

public struct Plan<Step: Sendable>: Sendable {
    public var steps: [Step]
    public var note: String?
    public var facts: Facts

    public init(steps: [Step], note: String? = nil, facts: Facts) {
        self.steps = steps
        self.note = note
        self.facts = facts
    }
}

/// Runs what it is given only if the rules allow it at that moment.
public typealias Gate = @Sendable (() throws -> Void) throws -> Void

public struct InstalledApp: Equatable, Sendable {
    public let info: AppInfo
    public let running: Bool

    public init(_ info: AppInfo, running: Bool) {
        self.info = info
        self.running = running
    }
}

/// What a look shows. Sizes and places are pixels of the screenshot.
public struct View: Equatable, Sendable {
    public var window: String
    public var width: Int
    public var height: Int
    public var elements: [Element]
    /// The window has more elements than were read.
    public var more: Bool
    public var jpeg: Data?

    public init(window: String, width: Int, height: Int, elements: [Element], more: Bool = false, jpeg: Data? = nil) {
        self.window = window
        self.width = width
        self.height = height
        self.elements = elements
        self.more = more
        self.jpeg = jpeg
    }
}

public struct Element: Codable, Equatable, Sendable {
    public var ref: String
    public var role: String
    public var name: String
    public var value: String?
    public var x, y, w, h: Int

    public init(ref: String, role: String, name: String, value: String? = nil, x: Int, y: Int, w: Int, h: Int) {
        self.ref = ref
        self.role = role
        self.name = name
        self.value = value
        (self.x, self.y, self.w, self.h) = (x, y, w, h)
    }
}
