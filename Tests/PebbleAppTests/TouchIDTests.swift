import LocalAuthentication
import Testing
import os

@testable import PebbleApp

/// `LAContext`, without a sensor.
private final class FakeCheck: OwnerCheck {
    enum Answer {
        case yes, no
        case error(LAError.Code)
        case yesWhenInvalidated
    }
    let answer: Answer
    private let calls = OSAllocatedUnfairLock(initialState: (asked: 0, invalidated: false))
    init(_ answer: Answer) { self.answer = answer }

    var asked: Int { calls.withLock { $0.asked } }

    func evaluatePolicy(_ policy: LAPolicy, localizedReason: String) async throws -> Bool {
        #expect(policy == .deviceOwnerAuthentication && localizedReason == "test")
        calls.withLock { $0.asked += 1 }
        switch answer {
        case .yes: return true
        case .no: return false
        case .error(let code): throw LAError(code)
        case .yesWhenInvalidated:
            while !calls.withLock({ $0.invalidated }) { await Task.yield() }
            return true
        }
    }
    func invalidate() { calls.withLock { $0.invalidated = true } }
}

@MainActor @Test func onlyAConfirmedPersonIsAYes() async {
    #expect(await TouchID { FakeCheck(.yes) }.confirm("test"))
    #expect(await !TouchID { FakeCheck(.no) }.confirm("test"))
    for code in [LAError.userCancel, .authenticationFailed, .systemCancel, .passcodeNotSet, .notInteractive] {
        #expect(await !TouchID { FakeCheck(.error(code)) }.confirm("test"))
    }
}

/// Stop closes the prompt, and a touch at the same moment does not count.
@MainActor @Test func aCancelledPromptIsANo() async {
    let check = FakeCheck(.yesWhenInvalidated)
    let prompt = Task { await TouchID { check }.confirm("test") }
    #expect(await eventually { check.asked == 1 })
    prompt.cancel()
    #expect(await !prompt.value)
}

@MainActor @Test func everyTouchIsANewOne() async {
    var made = 0
    let touch = TouchID {
        made += 1
        return FakeCheck(.yes)
    }
    _ = await touch.confirm("test")
    _ = await touch.confirm("test")
    #expect(made == 2)
}
