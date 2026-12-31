import Foundation
import PebbleProtocol
import Testing

@testable import PebbleControl

private let notes = "com.apple.Notes"

private func rules(_ settings: ControlSettings = settings(enabled: true)) -> Rules {
    var rules = Rules()
    rules.update(settings)
    return rules
}

private func code(_ body: () throws -> Void) -> ErrorCode? {
    do { try body() } catch { return (error as? DeviceError)?.code }
    return nil
}

@Test func offUntilSwitchedOn() {
    #expect(code { try Rules().check(chat: "a", locked: false) } == .off)
    #expect(code { try rules().check(chat: "a", locked: false) } == nil)
}

@Test func theSwitchesComeBeforeTheScreen() {
    let stopped = rules(settings(enabled: true, stoppedChats: ["a"]))
    #expect(code { try stopped.check(chat: "a", locked: true) } == .stopped)
    #expect(code { try stopped.check(chat: "b", locked: true) } == .locked)
    #expect(code { try stopped.check(chat: "b", locked: false) } == nil)
}

@Test func accessPerApp() {
    var rules = rules(
        settings(enabled: true, allowed: ["com.apple.calculator", "com.apple.Terminal"], blocked: ["org.Bank"]))
    #expect(rules.access("com.apple.Calculator", chat: "a", signer: team) == .allowed)
    #expect(rules.access(notes, chat: "a", signer: team) == .ask)
    #expect(rules.access("org.bank", chat: "a", signer: team) == .blocked)
    #expect(rules.access("com.apple.Terminal", chat: "a", signer: team) == .blocked)
    // Not asked yet is a no.
    #expect(code { try rules.check(chat: "a", app: notes, signer: team) } == .denied)
    rules.record(.once, chat: "a", app: notes, signer: team)
    #expect(rules.access(notes, chat: "a", signer: team) == .allowed)
    #expect(rules.access(notes, chat: "b", signer: team) == .ask)
    rules.end(chat: "a")
    #expect(rules.access(notes, chat: "a", signer: team) == .ask)
}

@Test func onceEndsWithStopOffAndRemove() {
    let on = settings(enabled: true, allowed: [notes])
    for change in [
        settings(enabled: false, allowed: [notes]),
        settings(enabled: true, allowed: [notes], stoppedChats: ["a"]),
    ] {
        var rules = rules(on)
        rules.record(.once, chat: "a", app: "x.y", signer: team)
        rules.update(change)
        rules.update(on)
        #expect(rules.access("x.y", chat: "a", signer: team) == .ask)
    }
    var rules = rules(on)
    rules.record(.once, chat: "a", app: notes, signer: team)
    rules.update(settings(enabled: true))
    #expect(rules.access(notes, chat: "a", signer: team) == .ask)
}

@Test func aNoIsQuietForAWhile() {
    var rules = rules()
    let now = ContinuousClock.now
    rules.record(.no, chat: "a", app: notes, signer: team, now: now)
    rules.end(chat: "a")
    #expect(!rules.shouldAsk(chat: "a", app: notes, signer: team, now: now + .seconds(5)))
    #expect(rules.shouldAsk(chat: "b", app: notes, signer: team, now: now + .seconds(5)))
    #expect(rules.shouldAsk(chat: "a", app: notes, signer: team, now: now + Rules.quiet))
}

@Test func permissions() {
    let none = Permissions(screen: false, accessibility: false)
    let noScreen = Permissions(screen: false, accessibility: true)
    #expect(code { try rules().check(permissions: none, screenshot: false) } == .permission)
    #expect(code { try rules().check(permissions: noScreen, screenshot: true) } == .permission)
    #expect(code { try rules().check(permissions: noScreen, screenshot: false) } == nil)
}

private let pebble = "https://pebble.example"

private func page(_ pages: [String?], complete: Bool = true, pebble: String? = pebble) -> ErrorCode? {
    code { try PageRule.check(pages: pages.map { $0.flatMap(URL.init) }, complete: complete, pebble: pebble) }
}

@Test(arguments: [
    "https://pebble.example/chat", "https://PEBBLE.example:8443/", "http://pebble.example.",
    "blob:https://pebble.example/1", "view-source:https://pebble.example/",
])
func pebblesPageIsBlocked(_ address: String) {
    #expect(page([address]) == .blocked)
    #expect(page(["https://other.example", address]) == .blocked)
}

@Test func otherPages() {
    let other = "https://other.example/?next=https://pebble.example"
    #expect(page([]) == nil)
    #expect(page([other, "about:blank"]) == nil)
    #expect(page([other, nil]) == .blocked)
    #expect(page([other], pebble: nil) == .blocked)
    #expect(page([], complete: false) == .blocked)
}

@Test func localhostHasThreeNames() {
    #expect(page(["http://[::1]:8000/"], pebble: "http://127.0.0.1:8000") == .blocked)
}

@Test(arguments: [
    "com.apple.Safari", "com.apple.Safari.WebApp.1234", "com.google.Chrome.app.abc", "org.mozilla.firefox",
    "com.example.browser", "COM.example.Browser.app.xyz",
])
func browsers(_ id: String) { #expect(Browsers.contains(id, handlers: ["com.example.Browser"])) }

@Test func notBrowsers() {
    #expect(!Browsers.contains("com.example.browserish", handlers: ["com.example.Browser"]))
    #expect(!Browsers.contains(notes, handlers: []))
}

@Test func onceIsLostWhenThePersonBlocks() {
    var rules = rules()
    rules.record(.once, chat: "a", app: notes, signer: team)
    rules.update(settings(enabled: true, blocked: [notes]))
    rules.update(settings(enabled: true))
    #expect(rules.access(notes, chat: "a", signer: team) == .ask)
}

@Test func everyEndingStartsANewGeneration() {
    var rules = rules()
    var last = rules.generation(chat: "a")
    let other = rules.generation(chat: "b")
    func isNew() -> Bool {
        defer { last = rules.generation(chat: "a") }
        return rules.generation(chat: "a") > last
    }
    rules.end(chat: "a")
    #expect(isNew())
    rules.update(settings(enabled: true, stoppedChats: ["a"]))
    #expect(isNew())
    rules.update(settings(enabled: true))
    #expect(!isNew())
    #expect(rules.generation(chat: "b") == other)
    rules.update(settings(enabled: false))
    #expect(isNew())
    #expect(rules.generation(chat: "b") > other)
}

@Test func onItsOwnNeedsAnAllowedApp() {
    let own: Set<OnItsOwn> = [OnItsOwn(chat: "a", app: notes)]
    #expect(
        rules(settings(enabled: true, allowed: [notes], onItsOwn: own)).isOnItsOwn(
            "com.apple.notes", chat: "a", signer: team))
    #expect(!rules(settings(enabled: true, onItsOwn: own)).isOnItsOwn(notes, chat: "a", signer: team))
    #expect(
        !rules(settings(enabled: true, allowed: [notes], blocked: [notes], onItsOwn: own)).isOnItsOwn(
            notes, chat: "a", signer: team))
}

@Test func theSigner() {
    let id = "com.apple.notes"
    let allowed = ControlSettings(enabled: true, allowed: [notes], onItsOwnApps: [notes], signers: [notes: team])
    var rules = rules(allowed)
    #expect(rules.access(id, chat: "a", signer: team) == .allowed)
    #expect(rules.isOnItsOwn(id, chat: "a", signer: team))
    for other in ["team:OTHER", nil] {
        #expect(rules.access(id, chat: "a", signer: other) == .ask)
        #expect(rules.shouldAsk(chat: "a", app: id, signer: other))
        #expect(!rules.isOnItsOwn(id, chat: "a", signer: other))
    }
    // Allowed once does not put another app on its own.
    rules.record(.once, chat: "a", app: notes, signer: "team:OTHER")
    #expect(rules.access(id, chat: "a", signer: "team:OTHER") == .allowed)
    #expect(!rules.isOnItsOwn(id, chat: "a", signer: "team:OTHER"))
    // No entry, or an app without a signature: asked about, also with "Always".
    let unknown = Rules().updated(.init(enabled: true, allowed: [notes]))
    #expect(unknown.access(id, chat: "a", signer: team) == .ask)
    #expect(unknown.access(id, chat: "a", signer: nil) == .ask)
}

@Test func theFourSettings() {
    let own = settings(enabled: true, allowed: [notes], onItsOwnApps: [notes])
    let table: [(ControlSettings, Access, Bool)] = [
        (settings(enabled: true), .ask, false),
        (settings(enabled: true, allowed: [notes]), .allowed, false),
        (own, .allowed, true),
        (settings(enabled: true, blocked: [notes]), .blocked, false),
        (settings(enabled: true, allowed: [notes], blocked: [notes], onItsOwnApps: [notes]), .blocked, false),
        // On its own is nothing without allowed.
        (settings(enabled: true, onItsOwnApps: [notes]), .ask, false),
    ]
    for (settings, access, own) in table {
        #expect(rules(settings).access(notes, chat: "a", signer: team) == access)
        #expect(rules(settings).isOnItsOwn(notes, chat: "a", signer: team) == own)
    }
}

extension Rules {
    fileprivate func updated(_ settings: ControlSettings) -> Rules {
        var rules = self
        rules.update(settings)
        return rules
    }
}

@Test func aRefusedTouchIsQuietForAWhile() {
    var rules = rules()
    let now = ContinuousClock.now
    #expect(rules.mayAskForTouch(chat: "a", app: notes, now: now))
    rules.touchRefused(chat: "a", app: notes, now: now)
    #expect(!rules.mayAskForTouch(chat: "a", app: notes.lowercased(), now: now + .seconds(119)))
    #expect(rules.mayAskForTouch(chat: "b", app: notes, now: now))
    #expect(rules.mayAskForTouch(chat: "a", app: "x.y", now: now))
    #expect(rules.mayAskForTouch(chat: "a", app: notes, now: now + .seconds(120)))
}
