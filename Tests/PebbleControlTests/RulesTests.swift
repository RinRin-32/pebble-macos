import Foundation
import PebbleProtocol
import Testing

@testable import PebbleControl

private let notes = "com.apple.Notes"

private func rules(_ settings: ControlSettings = .init(enabled: true)) -> Rules {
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
    let stopped = rules(.init(enabled: true, stoppedChats: ["a"]))
    #expect(code { try stopped.check(chat: "a", locked: true) } == .stopped)
    #expect(code { try stopped.check(chat: "b", locked: true) } == .locked)
    #expect(code { try stopped.check(chat: "b", locked: false) } == nil)
}

@Test func accessPerApp() {
    var rules = rules(
        .init(enabled: true, allowed: ["com.apple.calculator", "com.apple.Terminal"], blocked: ["org.Bank"]))
    #expect(rules.access("com.apple.Calculator", chat: "a") == .allowed)
    #expect(rules.access(notes, chat: "a") == .ask)
    #expect(rules.access("org.bank", chat: "a") == .blocked)
    #expect(rules.access("com.apple.Terminal", chat: "a") == .blocked)
    // Not asked yet is a no.
    #expect(code { try rules.check(chat: "a", app: notes) } == .denied)
    rules.record(.once, chat: "a", app: notes)
    #expect(rules.access(notes, chat: "a") == .allowed)
    #expect(rules.access(notes, chat: "b") == .ask)
    rules.end(chat: "a")
    #expect(rules.access(notes, chat: "a") == .ask)
}

@Test func onceEndsWithStopOffAndRemove() {
    let on = ControlSettings(enabled: true, allowed: [notes])
    for change in [
        ControlSettings(enabled: false, allowed: [notes]),
        ControlSettings(enabled: true, allowed: [notes], stoppedChats: ["a"]),
    ] {
        var rules = rules(on)
        rules.record(.once, chat: "a", app: "x.y")
        rules.update(change)
        rules.update(on)
        #expect(rules.access("x.y", chat: "a") == .ask)
    }
    var rules = rules(on)
    rules.record(.once, chat: "a", app: notes)
    rules.update(.init(enabled: true))
    #expect(rules.access(notes, chat: "a") == .ask)
}

@Test func aNoIsQuietForAWhile() {
    var rules = rules()
    let now = ContinuousClock.now
    rules.record(.no, chat: "a", app: notes, now: now)
    rules.end(chat: "a")
    #expect(!rules.shouldAsk(chat: "a", app: notes, now: now + .seconds(5)))
    #expect(rules.shouldAsk(chat: "b", app: notes, now: now + .seconds(5)))
    #expect(rules.shouldAsk(chat: "a", app: notes, now: now + Rules.quiet))
}

@Test func permissions() {
    let none = Permissions(screen: false, accessibility: false)
    let noScreen = Permissions(screen: false, accessibility: true)
    #expect(code { try rules().check(permissions: none, screenshot: false) } == .permission)
    #expect(code { try rules().check(permissions: noScreen, screenshot: true) } == .permission)
    #expect(code { try rules().check(permissions: noScreen, screenshot: false) } == nil)
}

@Test(arguments: [
    "https://pebble.example/chat", "https://PEBBLE.example:8443/", "http://pebble.example.",
    "blob:https://pebble.example/1", "view-source:https://pebble.example/",
])
func pebblesPageIsBlocked(_ page: String) {
    #expect(
        code {
            try PageRule.check(pages: [URL(string: page)], isBrowser: false, pebble: "https://pebble.example")
        } == .blocked)
}

@Test func otherPages() {
    let other = URL(string: "https://other.example/?next=https://pebble.example")
    let pebble = "https://pebble.example"
    #expect(code { try PageRule.check(pages: [other], isBrowser: true, pebble: pebble) } == nil)
    #expect(code { try PageRule.check(pages: [], isBrowser: false, pebble: pebble) } == nil)
    // A browser that does not say what it shows is not used.
    #expect(code { try PageRule.check(pages: [], isBrowser: true, pebble: pebble) } == .blocked)
    #expect(code { try PageRule.check(pages: [other, nil], isBrowser: true, pebble: pebble) } == .blocked)
    #expect(code { try PageRule.check(pages: [other], isBrowser: true, pebble: nil) } == .blocked)
}

@Test func localhostHasThreeNames() {
    #expect(
        code {
            try PageRule.check(
                pages: [URL(string: "http://[::1]:8000/")], isBrowser: true, pebble: "http://127.0.0.1:8000")
        } == .blocked)
}
