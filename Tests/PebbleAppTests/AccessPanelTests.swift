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

@MainActor @Test func allowCountsOnlyAfterAMoment() async {
    let app = AppInfo(bundleID: "com.example.a", name: "A")
    let chat = ChatSession(id: "c", title: "T")
    for (wait, expected) in [(Duration.seconds(60), AccessAnswer.no), (.zero, .always)] {
        let panel = AccessPanel(wait: wait)
        let question = Task { await panel.ask(app, chat) }
        #expect(await eventually { panel.panel != nil })
        panel.choose(.always)
        #expect((panel.panel == nil) == (expected == .always))
        panel.choose(.no)
        #expect(await question.value == expected)
    }
}
