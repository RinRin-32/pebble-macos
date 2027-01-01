import AppKit
import PebbleProtocol
import SwiftUI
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

/// The title bar cannot be seen, so it must not take room either.
@MainActor @Test func theQuestionHasNoEmptyStripOnTop() async throws {
    let panel = QuestionPanel()
    let question = Task { await panel.ask(app, chat, canBeAlways: true) }
    #expect(await eventually { panel.panel != nil })
    let window = try #require(panel.panel)
    let content = try #require(window.contentView)
    let height = window.frame.height
    window.contentView = nil
    // Outside of a window the buttons are a little higher.
    #expect(abs(content.fittingSize.height - height) < 10)
    question.cancel()
    _ = await question.value
}

/// White text on these has to be read, in light and dark (WCAG: 4.5 to 1).
@Test(arguments: [NSAppearance.Name.aqua, .darkAqua]) func whiteCanBeReadOnFilledButtons(_ look: NSAppearance.Name) {
    func light(_ part: CGFloat) -> Double { part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4) }
    for fill in [Color.mossFill, .chatFill] {
        var luminance = 1.0
        NSAppearance(named: look)?.performAsCurrentDrawingAppearance {
            let color = NSColor(fill).usingColorSpace(.sRGB)!
            luminance =
                0.2126 * light(color.redComponent) + 0.7152 * light(color.greenComponent)
                + 0.0722 * light(color.blueComponent)
        }
        #expect(1.05 / (luminance + 0.05) >= 4.5)
    }
}
