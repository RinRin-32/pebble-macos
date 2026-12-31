import ApplicationServices
import PebbleProtocol

/// The calls to macOS, without any decision in them. `RealMac` makes them;
/// tests use a fake, so every check around them runs without permissions.
public protocol MacSystem: Sendable {
    associatedtype Node: UINode

    var isLocked: Bool { get }
    var permissions: Permissions { get }
    func apps() -> [InstalledApp]
    func process(bundleID: String) -> MacProcess?
    func process(pid: pid_t) -> MacProcess?
    /// Anything that opens web links, and web pages saved as apps.
    func isBrowser(_ bundleID: String) -> Bool
    func root(of pid: pid_t) -> Node
    /// The windows of this process that are on the screen.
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
