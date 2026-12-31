import PebbleProtocol
import Testing

@testable import PebbleApp

/// Stop, a timeout and a lost connection all cancel the task.
@MainActor @Test func theQuestionGoesAwayWhenCancelled() async {
    let panel = AccessPanel()
    let question = Task {
        await panel.ask(AppInfo(bundleID: "com.example.a", name: "A"), ChatSession(id: "c", title: "T"))
    }
    #expect(await eventually { panel.panel != nil })
    #expect(panel.panel?.canBecomeMain == false && panel.panel?.isKeyWindow == false)
    question.cancel()
    #expect(await question.value == .no)
    #expect(panel.panel == nil)
}
