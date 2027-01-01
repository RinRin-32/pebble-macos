import ApplicationServices
import PebbleProtocol

/// The calls to macOS, without any decision in them. `RealMac` makes them;
/// tests use a fake, so every check around them runs without permissions.
public protocol MacSystem: Sendable {
    associatedtype Node: UINode

    var isLocked: Bool { get }
    var permissions: Permissions { get }
    func apps() -> [InstalledApp]
    /// Who signed the app that would be opened.
    func signer(bundleID: String) -> String?
    /// Who signed the app that runs.
    func signer(of pid: pid_t) -> String?
    /// The process this code runs in, and who signed it. Nil when that says
    /// nothing about pebble: not signed, or a tool of macOS.
    var ownPid: pid_t { get }
    var ownSigner: String? { get }
    /// Starts the app behind the others. False if there is no such app.
    func open(bundleID: String) -> Bool
    func process(bundleID: String) -> MacProcess?
    func process(pid: pid_t) -> MacProcess?
    /// Bundle ids of the apps that open web links.
    var webHandlers: Set<String> { get }
    func isInFront(_ pid: pid_t) -> Bool
    func root(of pid: pid_t) -> Node
    /// All windows of this process, also hidden ones.
    func windows(of pid: pid_t) -> [ScreenWindow]
    /// A JPEG of this window alone.
    func picture(of id: CGWindowID, pid: pid_t, scale: Scale) async throws -> Data
    /// Sends one event to this process only.
    func send(_ event: InputEvent, to pid: pid_t) throws
    func pause(milliseconds: Int)
}

public struct MacProcess: Equatable, Sendable {
    let pid: pid_t
    let bundleID: String
    let launched: Date?
}

public enum InputEvent: Equatable, Sendable {
    /// A press and its release belong together: Stop never leaves a button down.
    case click(CGPoint, ScreenWindow, MouseButton, number: Int)
    case scroll(CGPoint, ScreenWindow, Direction)
    case key(KeyCombo)
    case text(String)
}
