import ApplicationServices
import PebbleProtocol

@testable import PebbleControl

let calculator = "com.apple.calculator"

/// An element made for a test. Places are on the screen.
final class FakeNode: UINode, @unchecked Sendable {
    private let lock = NSLock()
    private var attributes: [String: Any]
    private var _read: Set<String> = []
    private var _done: [String] = []
    let actions: [String]
    var settable: Set<String> = []
    var pid: pid_t? = 7
    var answers = true
    var onSet: ((String, Any) -> Void)?
    var onRead: (([String]) -> Void)?

    init(
        _ role: String, _ title: String? = nil, _ frame: CGRect = .zero, value: Any? = nil, subrole: String? = nil,
        actions: [String] = [], _ children: [FakeNode] = []
    ) {
        attributes = [
            "AXRole": role, "AXPosition": frame.origin, "AXSize": frame.size, "AXChildren": children,
        ]
        self.actions = actions
        self["AXTitle"] = title
        self["AXValue"] = value
        self["AXSubrole"] = subrole
    }

    static func == (a: FakeNode, b: FakeNode) -> Bool { a === b }

    subscript(name: String) -> Any? {
        get { lock.withLock { attributes[name] } }
        set { lock.withLock { attributes[name] = newValue } }
    }
    /// The names of everything that was read, and what was done.
    var read: Set<String> { lock.withLock { _read } }
    var done: [String] { lock.withLock { _done } }

    func values(_ names: [String]) -> [String: Any]? {
        onRead?(names)
        return read(names)
    }
    private func read(_ names: [String]) -> [String: Any]? {
        lock.withLock {
            _read.formUnion(names)
            guard answers else { return nil }
            return attributes.filter { names.contains($0.key) }
        }
    }
    func canSet(_ name: String) -> Bool { settable.contains(name) }
    func set(_ name: String, _ value: Any) -> AXError {
        lock.withLock { _done.append("\(name)=\(value)") }
        onSet?(name, value)
        return .success
    }
    func perform(_ action: String) -> AXError {
        lock.withLock { _done.append(action) }
        return .success
    }
}

/// A Mac with one app and one window, and a list of the events it was sent.
final class FakeSystem: MacSystem, @unchecked Sendable {
    static let frame = CGRect(x: 100, y: 50, width: 400, height: 300)
    var isLocked = false
    var permissions = Permissions(screen: true, accessibility: true)
    var process: MacProcess? = MacProcess(pid: 7, bundleID: calculator, launched: nil)
    var webHandlers: Set<String> = []
    var inFront = false
    var screenWindows = [ScreenWindow(id: 1, frame: frame, title: "Window")]
    let window: FakeNode
    let app: FakeNode
    var events: [InputEvent] = []
    var pictures: [CGWindowID] = []
    var onEvent: ((Int) -> Void)?
    var onPicture: (() -> Void)?
    var opened: [String] = []
    var installed = true

    init(_ children: [FakeNode] = []) {
        window = FakeNode("AXWindow", "Window", Self.frame, children)
        app = FakeNode("AXApplication")
        app["AXFocusedWindow"] = window
    }

    /// Gives the keyboard to this element, as the app would.
    func focus(_ node: FakeNode?) {
        node?["AXWindow"] = window
        app["AXFocusedUIElement"] = node
    }

    func apps() -> [InstalledApp] { [] }
    var signers: [pid_t: String] = [7: team]
    var askedForSigner = 0
    func signer(bundleID: String) -> String? { fileSigner }
    func signer(of pid: pid_t) -> String? {
        askedForSigner += 1
        return signers[pid]
    }
    var ownPid: pid_t = 99
    var ownSigner: String? = "team:PEBBLE"
    var fileSigner = "file"
    func open(bundleID: String) -> Bool {
        if installed { opened.append(bundleID) }
        return installed
    }
    func process(bundleID: String) -> MacProcess? { process?.bundleID == bundleID ? process : nil }
    func process(pid: pid_t) -> MacProcess? { process?.pid == pid ? process : nil }
    func isInFront(_ pid: pid_t) -> Bool { inFront }
    func root(of pid: pid_t) -> FakeNode { app }
    func windows(of pid: pid_t) -> [ScreenWindow] { screenWindows }
    func picture(of id: CGWindowID, pid: pid_t, scale: Scale) async throws -> Data {
        pictures.append(id)
        onPicture?()
        return Data([1])
    }
    func send(_ event: InputEvent, to pid: pid_t) throws {
        precondition(pid == process?.pid)
        events.append(event)
        onEvent?(events.count)
    }
    func pause(milliseconds: Int) {}
}

let team = "team:ABC"

/// Settings as the app sends them: with who signed every allowed app.
func settings(
    enabled: Bool = false, allowed: Set<String> = [], blocked: Set<String> = [],
    pebbleOrigin: String? = nil, onItsOwn: Set<OnItsOwn> = [], onItsOwnApps: Set<String> = []
) -> ControlSettings {
    ControlSettings(
        enabled: enabled, allowed: allowed, blocked: blocked, pebbleOrigin: pebbleOrigin,
        onItsOwn: onItsOwn, onItsOwnApps: onItsOwnApps,
        signers: Dictionary(uniqueKeysWithValues: allowed.map { ($0, team) }))
}
