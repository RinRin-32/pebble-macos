import PebbleProtocol
import Testing

@testable import PebbleApp

private let app = AppInfo(bundleID: "com.example.a", name: "A")
private let chat = ChatSession(id: "c", title: "T")

/// Stop, a timeout and a lost connection all cancel the task.
@MainActor @Test func theQuestionGoesAwayWhenCancelled() async {
    let panel = QuestionPanel()
    let question = Task { await panel.ask(app, chat, canBeAlways: true) }
    #expect(await eventually { panel.panel != nil })
    #expect(panel.panel?.canBecomeMain == false && panel.panel?.isKeyWindow == false)
    question.cancel()
    #expect(await question.value == AccessChoice(.no))
    #expect(panel.panel == nil)
}

@MainActor @Test func aNewQuestionAnswersTheOldOneWithNo() async {
    let panel = QuestionPanel()
    let first = Task { await panel.show(SensitiveAction(app: app, window: "W", summary: "Click “Send”"), chat) }
    #expect(await eventually { panel.panel != nil })
    let second = Task { await panel.ask(app, chat, canBeAlways: true) }
    #expect(await first.value == false)
    #expect(await eventually { panel.panel != nil })
    second.cancel()
    #expect(await second.value.answer == .no)
}

@MainActor @Test func allowCountsOnlyAfterAMoment() async {
    for (wait, expected) in [(Duration.seconds(60), AccessAnswer.no), (.zero, .always)] {
        let panel = QuestionPanel(wait: wait)
        let question = Task { await panel.ask(app, chat, canBeAlways: true) }
        #expect(await eventually { panel.panel != nil })
        panel.choose(AccessChoice(.always))
        #expect((panel.panel == nil) == (expected == .always))
        panel.choose(AccessChoice(.no))
        #expect(await question.value.answer == expected)
    }
    let panel = QuestionPanel(wait: .seconds(60))
    let action = Task { await panel.show(SensitiveAction(app: app, window: "W", summary: "Click “Send”"), chat) }
    #expect(await eventually { panel.panel != nil })
    panel.choose(true)
    #expect(panel.panel != nil)
    panel.choose(false)
    #expect(await !action.value)
}
