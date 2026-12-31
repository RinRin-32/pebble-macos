import Foundation
import PebbleProtocol
import Testing

@testable import PebbleApp

/// "The app list in Settings" in docs/APPROVALS.md.
@MainActor
struct AppListTests {
    final class Signers { var all = ["com.example.a": "team:A", "com.example.b": "team:B"] }

    let preferences = freshPreferences()
    let touch = FakeTouch()
    let control = FakeControl()
    let signers = Signers()
    let computer: ComputerUse
    let a = AppInfo(bundleID: "com.example.a", name: "A")
    let b = AppInfo(bundleID: "com.example.b", name: "B")

    init() {
        computer = ComputerUse(
            preferences: preferences, authenticator: touch, signer: { [signers] in signers.all[$0] })
        computer.start { [control] _, _ in control }
        computer.setOn(true)
    }

    @Test func severalAppsTakeOneTouch() async {
        #expect(await computer.setAccess(.allowed, [b, a]))
        #expect(touch.reasons.count == 1)
        #expect(preferences.apps.map(\.app) == [a, b])
        #expect(control.settings?.allowed == ["com.example.a", "com.example.b"])
        #expect(control.settings?.signers == signers.all)
        #expect(control.settings?.onItsOwnApps == [])
    }

    @Test func withoutTheTouchNothingChanges() async {
        touch.answer = false
        #expect(await !computer.setAccess(.onItsOwn, [a, b]))
        #expect(preferences.apps.isEmpty)
    }

    /// From, to, and whether it is more access.
    @Test(
        arguments: [
            (nil, .never, false), (nil, .allowed, true), (nil, .onItsOwn, true),
            (.never, nil, true), (.never, .allowed, true), (.never, .onItsOwn, true),
            (.allowed, nil, false), (.allowed, .never, false), (.allowed, .onItsOwn, true),
            (.onItsOwn, nil, false), (.onItsOwn, .never, false), (.onItsOwn, .allowed, false),
        ] as [(AppAccess?, AppAccess?, Bool)])
    func onlyMoreAccessTakesATouch(_ from: AppAccess?, _ to: AppAccess?, _ more: Bool) async {
        await computer.setAccess(from, [a])
        touch.reasons = []
        await computer.setAccess(to, [a])
        #expect(touch.reasons.isEmpty != more)
        #expect(preferences.access(a.bundleID) == to)
        #expect(control.settings?.blocked.contains(a.bundleID) == (to == .never))
        #expect(control.settings?.allowed.contains(a.bundleID) == (to == .allowed || to == .onItsOwn))
        #expect(control.settings?.onItsOwnApps.contains(a.bundleID) == (to == .onItsOwn))
    }

    @Test(arguments: ["com.apple.Terminal", Preferences.ownBundleID])
    func someAppsCannotBeAdded(_ id: String) async {
        let app = AppInfo(bundleID: id, name: "X")
        #expect(computer.refusal(app) != nil)
        await computer.setAccess(.onItsOwn, [app])
        #expect(preferences.apps.isEmpty && touch.reasons.isEmpty)
    }

    @Test func stopPausesOnItsOwnUntilSwitchedOnAgain() async {
        await computer.setAccess(.onItsOwn, [a])
        computer.stop()
        #expect(control.settings?.onItsOwnApps == [] && control.settings?.allowed == ["com.example.a"])
        computer.setOn(false)
        #expect(control.settings?.onItsOwnApps == [])
        computer.setOn(true)
        #expect(control.settings?.onItsOwnApps == ["com.example.a"])
    }

    @Test func anUnsignedAppHasNoSignerToCompare() async {
        signers.all = [:]
        await computer.setAccess(.allowed, [a])
        #expect(control.settings?.signers == [:])
    }

    @Test func remembersWhenAnAppWasUsed() async {
        await computer.setAccess(.allowed, [a, b])
        var answers = 0
        computer.send = { _ in answers += 1 }
        computer.receive(request("1", .listApps))
        #expect(await eventually { answers == 1 })
        #expect(preferences.apps.allSatisfy { $0.lastUsed == nil })
        computer.receive(request("2", app: a.bundleID))
        #expect(await eventually { answers == 2 })
        #expect(preferences.apps.map { $0.lastUsed != nil } == [true, false])
    }

    @Test func theListIsKept() async {
        let store = UserDefaults(suiteName: "pebble-tests-\(UUID().uuidString)")!
        let entry = AppEntry(app: a, access: .onItsOwn, signer: "team:A", lastUsed: .now)
        Preferences(store: store).apps = [entry]
        #expect(Preferences(store: store).apps == [entry])
    }

    @Test func findsInstalledApps() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "apps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for (path, id) in [("Zed.app", "z"), ("Folder/One.app", "com.example.one"), ("Copy.app", "z")] {
            let contents = root.appending(path: path).appending(path: "Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL"]
            try PropertyListEncoder().encode(info).write(to: contents.appending(path: "Info.plist"))
        }
        let found = InstalledApp.all(in: [root]) { $0.bundleID == "z" ? "no" : nil }
        #expect(Set(found.map(\.id)) == ["z", "com.example.one"] && found.count == 2)
        #expect(found.first { $0.id == "z" }?.refusal == "no")
    }
}
