import Darwin
import PebbleProtocol
import Testing

@testable import PebbleControl

/// An agent must never get at pebble's own window: it could approve its own
/// requests there. SAFETY.md, rule 8.
struct OwnAppTests {
    /// Three ways to be pebble. The app on the fake Mac is one of them.
    enum Disguise: CaseIterable { case thisProcess, sameSigner, name }

    private func mac() -> FakeSystem {
        FakeSystem([FakeNode("AXButton", "Approve", FakeSystem.frame, actions: ["AXPress"])])
    }
    private func disguise(_ mac: FakeSystem, _ how: Disguise) {
        switch how {
        case .thisProcess: mac.ownPid = 7
        case .sameSigner: mac.ownSigner = team
        case .name: mac.process = MacProcess(pid: 7, bundleID: "io.github.RinRin32.pebble", launched: nil)
        }
    }
    private func isRefused(_ body: () async throws -> Void) async -> Bool {
        do { try await body() } catch { return (error as? DeviceError)?.code == .blocked }
        return false
    }

    @Test(arguments: Disguise.allCases)
    func itIsNotOpenedOrLookedAt(_ how: Disguise) async {
        let mac = mac()
        disguise(mac, how)
        let desktop = WindowDesktop(system: mac)
        let name = mac.process!.bundleID
        #expect(await desktop.isPebble(name))
        #expect(await isRefused { try await desktop.open(name) { try $0() } })
        #expect(await isRefused { _ = try await desktop.look(at: name, screenshot: true, pebble: nil) })
        // Not even touched.
        #expect(mac.opened.isEmpty && mac.pictures.isEmpty && mac.app.done.isEmpty && mac.window.read.isEmpty)
    }

    /// Between the look and the event, as the last wall before it.
    @Test(arguments: [Disguise.thisProcess, .sameSigner])
    func noEventIsSentToIt(_ how: Disguise) async throws {
        let button = FakeNode("AXButton", "Approve", FakeSystem.frame, actions: ["AXPress"])
        let mac = FakeSystem([button])
        let desktop = WindowDesktop(system: mac)
        let (_, target) = try await desktop.look(at: calculator, screenshot: false, pebble: nil)
        let steps: [WindowDesktop<FakeSystem>.Step] = [
            .press("e1"), .mouse(x: 5, y: 5, ref: nil, .left, number: 1), .key(.returnKey, nil),
            .scroll(x: 5, y: 5, .down),
        ]
        disguise(mac, how)
        for step in steps {
            #expect(await isRefused { try await desktop.send(step, to: target) { try $0() } })
        }
        #expect(await isRefused { _ = try await desktop.plan(.key(.returnKey), on: target) })
        #expect(mac.events.isEmpty && button.done.isEmpty)
    }

    /// Not running: who signed the file counts.
    @Test func aCopyThatDoesNotRunYet() async {
        let mac = mac()
        mac.fileSigner = "team:PEBBLE"
        let desktop = WindowDesktop(system: mac)
        #expect(await desktop.isPebble("org.copy"))
        #expect(await isRefused { try await desktop.open("org.copy") { try $0() } })
        #expect(mac.opened.isEmpty)
    }

    /// Without a signature of our own, apps without one are not all pebble.
    @Test func otherAppsAreNotPebble() async throws {
        let mac = mac()
        let desktop = WindowDesktop(system: mac)
        #expect(await !desktop.isPebble(calculator))
        mac.ownSigner = nil
        mac.signers = [:]
        let unsigned = WindowDesktop(system: mac)
        #expect(await !unsigned.isPebble(calculator))
        _ = try await unsigned.look(at: calculator, screenshot: false, pebble: nil)
    }

    /// The real one knows itself. A test runs in a tool of Apple, whose signer
    /// would stand for every app of macOS.
    @Test func theRealOneKnowsItself() {
        #expect(RealMac().ownPid == getpid())
        #expect(RealMac.nameable("apple") == nil && RealMac.nameable("team:A") == "team:A")
        #expect(RealMac().ownSigner == RealMac.nameable(AppSigner.of(process: getpid())))
    }
}
