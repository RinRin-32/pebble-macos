import Foundation

/// A piece of an answer, for a view to draw. The text in it has bold, code and
/// links as Foundation's attributes, which SwiftUI's `Text` shows by itself.
public indirect enum Block: Equatable, Sendable {
    case text(AttributedString)
    case heading(Int, AttributedString)
    case code(language: String, String)
    /// TeX, on lines of its own.
    case formula(String)
    /// From the web: to be loaded only when the person wants it.
    case picture(URL, title: String)
    case quote(Callout?, [Block])
    case list(List)
    case table(Table)
    case line

    public enum Callout: String, Sendable {
        case note, tip, important, warning, caution
    }

    public struct List: Equatable, Sendable {
        public struct Item: Equatable, Sendable {
            public let blocks: [Block]
            /// Nil: no box to tick.
            public let isDone: Bool?
        }
        /// The first number. Nil: points.
        public let start: Int?
        public let items: [Item]
    }

    public struct Table: Equatable, Sendable {
        public enum Alignment: Sendable { case leading, center, trailing }
        /// One for each column.
        public let alignments: [Alignment]
        public let head: [AttributedString]
        /// Each as long as the head.
        public let rows: [[AttributedString]]
    }
}

/// An answer as blocks. While it is being written only its end is read again,
/// and the blocks before stay as they are.
public struct Blocks: Equatable, Sendable {
    public var all: [Block] { done + last }
    /// For the tests.
    var unfinished: Int { last.count }
    private var done: [Block] = []
    private var last: [Block] = []
    private var text = ""
    /// How much of the text is in `done`, in bytes.
    private var count = 0
    private var isFinished = false

    public init(_ text: String = "", isFinished: Bool = true) { update(text, isFinished: isFinished) }

    /// Call it with the whole text so far. At the end everything is read once more,
    /// because the last line can still say where a link further up goes.
    public mutating func update(_ new: String, isFinished: Bool) {
        let new = Self.clean(new)
        if new == text, isFinished == self.isFinished { return }
        if isFinished || !new.utf8.starts(with: text.utf8) { (done, count) = ([], 0) }
        (text, self.isFinished) = (new, isFinished)
        let rest = String(decoding: new.utf8.dropFirst(count), as: UTF8.self)
        let read = MarkdownReader.read(rest, isFinished: isFinished)
        done += read.done
        last = read.last
        count += read.count
    }

    /// One kind of line end, and nothing that is only meant for the voice, like
    /// `[[lang:ja]]`, also not the beginning of it.
    private static func clean(_ text: String) -> String {
        var text = text
        if text.utf8.contains(13) {
            text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        }
        if text.contains("[[") {
            text.replace(#/\[\[lang:[\w\-]+\]\]|\[\[(l(a(n(g(:[\w\-]*\]?)?)?)?)?)?$/#, with: "")
        }
        text.unicodeScalars.removeAll { $0 == Formulas.first || $0 == Formulas.last }
        return text
    }
}
