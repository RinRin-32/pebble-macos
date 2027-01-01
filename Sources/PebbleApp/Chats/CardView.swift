import PebbleKit
import SwiftUI

/// Pebble asks whether something may be done. What may be pressed is decided in
/// `PebbleKit`; this view only tells it what was on the screen and who pressed.
struct CardView: View {
    let live: LiveChat
    let card: OpenCard
    let person: String?
    /// The part of the window where the chat can be seen.
    let screen: CGRect
    @State private var showsMore = false
    @State private var note = ""
    @State private var problem: String?

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Label {
                    Text(question).font(.headline)
                } icon: {
                    Image(systemName: "hand.raised.fill").foregroundStyle(Color.chatOrange)
                }
                ForEach(Array(card.card.items.enumerated()), id: \.offset) { place, item in
                    CardItemView(item: item, screen: screen) { live.showedAll(item.text, of: place, in: card.id) }
                }
                if card.card.isJudging {
                    Label("Pebble is still judging the risk…", systemImage: "gauge.with.dots.needle.33percent")
                        .foregroundStyle(.secondary)
                }
                if showsMore { more }
                if let line = problem ?? reason { Text(line).font(.callout).foregroundStyle(.secondary) }
                buttons
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
        // At another place a click that was on its way must not hit it.
        .onGeometryChange(for: CGPoint.self) {
            $0.frame(in: .global).origin
        } action: { _ in
            live.appeared(card.id)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            live.appeared(card.id)
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Pebble asks for your approval")
    }

    private var question: String {
        let items = card.card.items
        if items.count > 1 { return "Allow these \(items.count) steps?" }
        return items.first?.tool == "bash" ? "Run this command?" : "Allow this?"
    }

    private var reason: String? { card.obstacle(to: .once, by: person).flatMap(Words.obstacle) }

    private var buttons: some View {
        HStack {
            if card.isSending { ProgressView().controlSize(.small).accessibilityLabel("Sending") }
            Spacer()
            Button(showsMore ? "Less" : "More…") { showsMore.toggle() }
            Button("Deny") { answer(.no) }.disabled(card.obstacle(to: .no, by: person) != nil)
            // No key of its own: Return while typing must not approve.
            Button("Approve") { answer(.once) }.buttonStyle(.borderedProminent)
                .disabled(card.obstacle(to: .once, by: person) != nil)
        }
    }

    /// "Always" is a button like the others, not an entry in a menu, so that it
    /// can be seen who pressed it.
    private var more: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("A word to pebble about your answer", text: $note, axis: .vertical).lineLimit(1...4)
            if !card.alwaysLabels.isEmpty {
                HStack {
                    Text("From now on, do not ask in this chat about: \(card.alwaysLabels.joined(separator: ", "))")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Always approve") { answer(.always) }
                        .disabled(card.obstacle(to: .always, by: person) != nil)
                }
            }
        }
    }

    private func answer(_ decision: Decision) {
        // Right now: later another event is the current one.
        let press = Press.now()
        problem = nil
        Task {
            do { try await live.answer(card.id, decision, note: note, press: press) } catch {
                problem = Words.problem(error)
            }
        }
    }
}

struct CardItemView: View {
    let item: Card.Item
    let screen: CGRect
    let showedAll: () -> Void
    @State private var window = CGRect.zero
    @State private var end = CGRect.zero

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Before everything else: the advice can be milder than the risk.
            if let risk = item.verdict?.risk, !risk.isEmpty {
                let isHigh = ["high", "critical"].contains(risk)
                Label(
                    "\(risk.capitalized) risk",
                    systemImage: isHigh ? "exclamationmark.triangle.fill" : "gauge.with.dots.needle.33percent"
                )
                .fontWeight(.semibold).foregroundStyle(isHigh ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: item.text).font(.body.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1)
                        .onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .global)
                        } action: {
                            end = $0
                        }
                }
                .padding(10)
            }
            .frame(maxHeight: 220).fixedSize(horizontal: false, vertical: true)
            .background(.background.opacity(0.6), in: .rect(cornerRadius: 8))
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .global)
            } action: {
                window = $0
            }
            if let summary = item.verdict?.summary, !summary.isEmpty {
                Text(verbatim: summary.showingHidden).foregroundStyle(.secondary)
            }
            if item.isAsked, !item.isComplete {
                Warning(
                    text: (item.hasWholeText ? "" : "Pebble may have shortened this text. ")
                        + "More than this could run."
                ).font(.callout)
            }
            if let error = item.error { Warning(text: error).font(.callout) }
        }
        .onChange(of: isEndSeen, initial: true) { if isEndSeen { showedAll() } }
        .onChange(of: item.text) { if isEndSeen { showedAll() } }
    }

    private var isEndSeen: Bool { CardItemView.isSeen(end, in: window, on: screen) }

    /// The last line, in the box of the card and in the part of the window where
    /// the chat is.
    static func isSeen(_ end: CGRect, in box: CGRect, on screen: CGRect) -> Bool {
        let seen = box.intersection(screen)
        return end.height > 0 && !seen.isNull && end.minY >= seen.minY && end.maxY <= seen.maxY
    }
}
