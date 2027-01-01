import Foundation

/// Takes the formulas out of a text, before Markdown sees their stars and
/// backslashes. `$$…$$` and `\[…\]` on lines of their own, `\(…\)` in a line,
/// as on pebble's web page. A single `$` is money.
struct Formulas {
    struct Formula: Equatable {
        let tex: String
        let isOwnLine: Bool
        let source: String
    }
    /// With a mark for each formula.
    private(set) var text = ""
    private(set) var all: [Formula] = []
    /// Where one begins that has no end yet, in `text`.
    private(set) var open: String.Index?

    /// Unicode has these two for a program's own use. `Blocks` takes them out of
    /// every text, so none can pretend to be a mark.
    static let (first, last) = (Unicode.Scalar(0xFDD0 as UInt32)!, Unicode.Scalar(0xFDD1 as UInt32)!)
    /// An end that does not come for so long is not coming.
    static let longest = 10_000

    init(_ source: String = "") {
        guard source.contains("$$") || source.contains("\\[") || source.contains("\\(") else {
            text = source
            return
        }
        var openAt: Int?
        var place = source.startIndex
        var isLineStart = true
        while place < source.endIndex {
            let rest = source[place...]
            if isLineStart, let end = Self.endOfFence(rest) {
                text += source[place..<end]
                place = end
                continue
            }
            isLineStart = source[place] == "\n"
            var end = source.index(after: place)
            switch source[place] {
            case "`": end = Self.endOfCode(rest)
            case "\\", "$":
                guard let (formula, after) = Self.formula(rest) else {
                    let begins = rest.hasPrefix("$$") || rest.hasPrefix("\\[")
                    if begins, openAt == nil, rest.utf8.count < Self.longest { openAt = text.utf8.count }
                    // `\\` and `\$` are two characters that belong together.
                    if source[place] == "\\" || begins, end < source.endIndex, source[end] != "\n" {
                        end = source.index(after: end)
                    }
                    break
                }
                text += "\(Self.first)\(all.count)\(Self.last)"
                all.append(formula)
                place = after
                continue
            default: break
            }
            text += source[place..<end]
            place = end
        }
        open = openAt.map { text.utf8.index(text.startIndex, offsetBy: $0) }
    }

    /// Puts the formulas back as they were written.
    func original(_ part: some StringProtocol) -> String {
        Self.pieces(part).map { piece in
            switch piece {
            case .text(let text): text
            case .mark(let number): all.indices.contains(number) ? all[number].source : ""
            }
        }.joined()
    }

    enum Piece: Equatable {
        case text(String)
        case mark(Int)
    }
    static func pieces(_ text: some StringProtocol) -> [Piece] {
        var (pieces, rest) = ([Piece](), Substring(text).unicodeScalars[...])
        while let start = rest.firstIndex(of: first), let end = rest[start...].firstIndex(of: last) {
            if start > rest.startIndex { pieces.append(.text(String(rest[..<start]))) }
            pieces.append(.mark(Int(String(rest[rest.index(after: start)..<end])) ?? -1))
            rest = rest[rest.index(after: end)...]
        }
        if !rest.isEmpty { pieces.append(.text(String(rest))) }
        return pieces
    }

    private static func formula(_ rest: Substring) -> (Formula, after: String.Index)? {
        let kinds = [("$$", "$$", true), ("\\[", "\\]", true), ("\\(", "\\)", false)]
        guard let (_, end, isOwnLine) = kinds.first(where: { rest.hasPrefix($0.0) }) else { return nil }
        var inside = rest.dropFirst(2)
        if !isOwnLine { inside = inside.prefix { $0 != "\n" } }
        guard let close = inside.range(of: end) else { return nil }
        let tex = inside[..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tex.isEmpty else { return nil }
        let source = String(rest[..<close.upperBound])
        return (Formula(tex: tex, isOwnLine: isOwnLine, source: source), close.upperBound)
    }

    /// A block between ``` or ~~~, also behind a list point or `>`.
    private static func endOfFence(_ rest: Substring) -> String.Index? {
        let line = rest.prefix { $0 != "\n" }
        let fence = line.drop { " \t>-*+.)".contains($0) || $0.isNumber }
        guard let mark = fence.first, mark == "`" || mark == "~" else { return nil }
        let run = fence.prefix { $0 == mark }
        guard run.count >= 3, mark == "~" || !fence.dropFirst(run.count).contains("`") else { return nil }
        var place = line.endIndex
        while place < rest.endIndex {
            place = rest.index(after: place)
            let next = rest[place...].prefix { $0 != "\n" }
            let close = next.drop { " \t>".contains($0) }
            place = next.endIndex
            let isClose = close.allSatisfy { $0 == mark || $0 == " " || $0 == "\t" || $0 == "\r" }
            if isClose, close.prefix(while: { $0 == mark }).count >= run.count { return place }
        }
        return rest.endIndex
    }

    /// Code in a line ends with as many marks as it began with, in the same paragraph.
    private static func endOfCode(_ rest: Substring) -> String.Index {
        let run = rest.prefix { $0 == "`" }
        var place = run.endIndex
        while place < rest.endIndex {
            if rest[place...].hasPrefix("\n\n") { break }
            guard rest[place] == "`" else {
                place = rest.index(after: place)
                continue
            }
            let next = rest[place...].prefix { $0 == "`" }
            if next.count == run.count { return next.endIndex }
            place = next.endIndex
        }
        return run.endIndex
    }
}
