import Foundation
import PebbleKit

/// What the chat shows from top to bottom. Steps right behind each other are
/// one row that can be opened.
struct ChatRow: Identifiable, Equatable {
    enum Content: Equatable {
        case message(Chat.Message)
        case answer(Chat.Answer)
        case steps([Chat.Step])
        case note(Chat.Note, String)
    }
    let id: Int
    var content: Content

    /// `waiting`: steps a card asks about. The card shows them.
    static func rows(_ entries: [Chat.Entry], waiting: Set<String> = []) -> [ChatRow] {
        entries.reduce(into: []) { rows, entry in
            switch entry.content {
            case .message(let message): rows.append(ChatRow(id: entry.id, content: .message(message)))
            case .answer(let answer): rows.append(ChatRow(id: entry.id, content: .answer(answer)))
            case .note(let note, let text): rows.append(ChatRow(id: entry.id, content: .note(note, text)))
            case .step(let step):
                if waiting.contains(step.call) { return }
                if case .steps(let steps)? = rows.last?.content {
                    rows[rows.count - 1].content = .steps(steps + [step])
                } else {
                    rows.append(ChatRow(id: entry.id, content: .steps([step])))
                }
            }
        }
    }
}

/// The side menu, by time.
struct ChatSection: Identifiable, Equatable {
    let title: String
    let chats: [ListedChat]
    var id: String { title }

    static func sections(
        pinned: [ListedChat], recent: [ListedChat], search: String, now: Date = .now, calendar: Calendar = .current
    ) -> [ChatSection] {
        func found(_ chats: [ListedChat]) -> [ListedChat] {
            let words = search.trimmingCharacters(in: .whitespaces)
            return words.isEmpty ? chats : chats.filter { $0.shownTitle.localizedCaseInsensitiveContains(words) }
        }
        let today = calendar.startOfDay(for: now)
        func title(_ chat: ListedChat) -> String {
            guard let updated = chat.updated else { return "Earlier" }
            // A clock can be a little ahead: that is still today.
            if updated >= today { return "Today" }
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: updated), to: today).day ?? 0
            return days == 1 ? "Yesterday" : days <= 7 ? "Last 7 days" : "Earlier"
        }
        let byTime = Dictionary(grouping: found(recent), by: title)
        let all =
            [ChatSection(title: "Pinned", chats: found(pinned))]
            + ["Today", "Yesterday", "Last 7 days", "Earlier"].map { ChatSection(title: $0, chats: byTime[$0] ?? []) }
        return all.filter { !$0.chats.isEmpty }
    }
}

extension ListedChat {
    var shownTitle: String { title.isEmpty ? "New chat" : title }
    var symbol: String {
        isCoordinator ? "point.3.connected.trianglepath.dotted" : persona == "chat" ? "bubble.left" : "hammer"
    }
}
