import Foundation
import PebbleKit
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
            preferences: preferences, authenticator: touch, installed: fakeInstalled,
            signer: { [signers] in signers.all[$0] },
            isBrowser: { $0 == "com.example.browser" })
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

    /// The touch is for what was chosen before.
    @Test(arguments: [.never, nil, .allowed] as [AppAccess?])
    func lessAccessDuringTheTouchStays(_ less: AppAccess?) async {
        await computer.setAccess(.allowed, [a, b])
        touch.meanwhile = { [computer, a] in
            #expect(computer.pending == ["com.example.a", "com.example.b"])
            await computer.setAccess(less, [a])
        }
        #expect(await computer.setAccess(.onItsOwn, [a, b]))
        #expect(touch.reasons.count == 2)
        #expect(preferences.access(a.bundleID) == less && preferences.access(b.bundleID) == .onItsOwn)
        #expect(control.settings?.onItsOwnApps == ["com.example.b"])
        #expect(computer.pending.isEmpty)
    }

    @Test(arguments: ["stop", "off", "off and on", "address"])
    func whatEndsEverythingEndsAPendingTouch(_ end: String) async {
        touch.meanwhile = { [computer] in
            switch end {
            case "stop": computer.stop()
            case "address": computer.setAddress(PebbleAddress("https://other.example")!)
            default:
                computer.setOn(false)
                if end == "off and on" { computer.setOn(true) }
            }
        }
        #expect(await !computer.setAccess(.onItsOwn, [a]))
        #expect(preferences.apps.isEmpty && computer.confirmed.isEmpty && computer.pending.isEmpty)
    }

    @Test func oneTouchAtATimeForAnApp() async {
        touch.meanwhile = { [computer, touch, a] in
            touch.meanwhile = {}
            #expect(await !computer.setAccess(.onItsOwn, [a]))
        }
        #expect(await computer.setAccess(.allowed, [a]))
        #expect(touch.reasons.count == 1 && preferences.access(a.bundleID) == .allowed)
        touch.answer = false
        await computer.setAccess(.onItsOwn, [a])
        #expect(computer.pending.isEmpty)
    }

    @Test func lastUsedIsAlsoShownForWhatCannotBeUsed() {
        func note(_ id: String) -> String {
            let app = AppInfo(bundleID: id, name: "X")
            return AppRow(entry: AppEntry(app: app, access: .allowed, lastUsed: .now), computer: computer).note ?? ""
        }
        #expect(note("com.example.browser").contains("Browsers") && note("com.example.browser").contains("Last used"))
        #expect(note("com.example.a").contains("Not signed") && !note("com.example.browser").contains("Not signed"))
    }

    @Test(arguments: ["com.apple.Terminal", "com.example.browser", Preferences.ownBundleID])
    func someAppsCannotBeAdded(_ id: String) async {
        let app = AppInfo(bundleID: id, name: "X")
        #expect(computer.refusal(app) != nil)
        await computer.setAccess(.onItsOwn, [app])
        #expect(preferences.apps.isEmpty && touch.reasons.isEmpty)
        // It was allowed before it became one, or by an older version.
        preferences.apps = [AppEntry(app: app, access: .allowed)]
        await computer.setAccess(nil, [app])
        #expect(preferences.apps.isEmpty && touch.reasons.isEmpty)
    }

    @Test func stopHoldsOnItsOwnUntilSwitchedOnAgain() async {
        await computer.setAccess(.onItsOwn, [a])
        computer.stop()
        #expect(control.settings?.enabled == false)
        await computer.setAccess(.onItsOwn, [b])
        #expect(control.settings?.enabled == false)
        computer.setOn(true)
        #expect(control.settings?.enabled == true && control.settings?.onItsOwnApps == [])
        #expect(computer.unconfirmed.count == 2)
    }

    /// Another app took the place of the one that was allowed.
    @Test(arguments: [AppAccess.allowed, .onItsOwn])
    func onlyATouchAcceptsANewSigner(_ access: AppAccess) async {
        await computer.setAccess(.onItsOwn, [a])
        signers.all[a.bundleID] = "team:Other"
        touch.answer = false
        await computer.setAccess(access, [a])
        await computer.setAccess(.allowed, [a])
        #expect(preferences.access(a.bundleID) == .allowed)
        #expect(control.settings?.signers == ["com.example.a": "team:A"])
        touch.answer = true
        // Swapped again while macOS waits: that one was not confirmed.
        touch.meanwhile = { [signers, a] in signers.all[a.bundleID] = "team:Third" }
        await computer.setAccess(.onItsOwn, [a])
        #expect(control.settings?.signers == ["com.example.a": "team:Other"])
    }

    @Test(arguments: [nil, "team:A"])
    func alwaysNeedsASigner(_ signer: String?) async {
        signers.all[a.bundleID] = signer
        var offered: Bool?
        var asking: AskAccess = { _, _ in .no }
        computer.start { [control] ask, _ in
            asking = ask
            return control
        }
        computer.askPerson = {
            offered = $2
            return .init(.always)
        }
        #expect(await asking(a, ChatSession(id: "c", title: "T")) == (signer == nil ? .no : .always))
        #expect(offered == (signer != nil))
        #expect(preferences.apps.isEmpty == (signer == nil))
        #expect(touch.reasons.isEmpty == (signer == nil))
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
        let store = MemoryDefaults()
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

@MainActor @Test func theBrowsersOfThisMacAreKnown() {
    #expect(AppLookup.isBrowser("com.apple.Safari"))
    #expect(!AppLookup.isBrowser("com.apple.calculator"))
}
