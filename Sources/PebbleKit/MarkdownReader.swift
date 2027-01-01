import Foundation
import Markdown
import cmark_gfm
import cmark_gfm_extensions

/// Markdown to blocks.
struct MarkdownReader {
    /// Apple's reader calls itself for each level, and a few hundred crash the app.
    /// Nobody writes that by hand, but an answer or a web page can have it.
    static let deepest = 60

    struct Result {
        /// Blocks that nothing more can change, and how many bytes they are.
        var done: [Block] = []
        var count = 0
        var last: [Block] = []
    }

    private let formulas: Formulas
    private let lines: [Substring]

    static func read(_ source: String, isFinished: Bool) -> Result {
        let formulas = Formulas(source)
        guard depth(of: formulas.text) <= deepest else { return Result(last: [.text(AttributedString(source))]) }
        let lines = formulas.text.split(separator: "\n", omittingEmptySubsequences: false)
        let reader = MarkdownReader(formulas: formulas, lines: lines)
        let parts = Array(Document(parsing: formulas.text, options: .disableSmartOpts).children)
        var result = Result()
        if !isFinished, let cut = reader.cut(parts) {
            result.done = parts[..<cut.part].flatMap { reader.blocks($0) }
            result.count = formulas.original(formulas.text[..<cut.place]).utf8.count
            result.last = parts[cut.part...].flatMap { reader.blocks($0) }
        } else {
            result.last = parts.flatMap { reader.blocks($0) }
        }
        return result
    }

    /// Where the last block begins. The ones before it are finished then. Its first
    /// line has to be complete ("2" can become "2. …" of the list before), and no
    /// formula may be open before it.
    private func cut(_ parts: [any Markup]) -> (part: Int, place: String.Index)? {
        for part in parts.indices.dropFirst().reversed() {
            guard let line = parts[part].range?.lowerBound.line, line < lines.count else { continue }
            // Text right above a table has no place of its own, and the table names that of the text.
            if parts[part - 1].range == nil { continue }
            let place = lines[line - 1].startIndex
            if let open = formulas.open, open < place { continue }
            return (part, place)
        }
        return nil
    }

    /// Of the reader below Apple's, which goes through a text without calling itself.
    private static func depth(of text: String) -> Int {
        cmark_gfm_core_extensions_ensure_registered()
        let parser = cmark_parser_new(CMARK_OPT_TABLE_SPANS)
        defer { cmark_parser_free(parser) }
        for name in ["table", "strikethrough", "tasklist"] {
            cmark_parser_attach_syntax_extension(parser, cmark_find_syntax_extension(name))
        }
        cmark_parser_feed(parser, text, text.utf8.count)
        guard let root = cmark_parser_finish(parser) else { return 0 }
        defer { cmark_node_free(root) }
        var (node, depth, deepest) = (root, 1, 1)
        while true {
            if let child = cmark_node_first_child(node) {
                (node, depth) = (child, depth + 1)
                deepest = max(deepest, depth)
                continue
            }
            while node != root, cmark_node_next(node) == nil, let parent = cmark_node_parent(node) {
                (node, depth) = (parent, depth - 1)
            }
            guard node != root, let next = cmark_node_next(node) else { return deepest }
            node = next
        }
    }

    // MARK: Blocks

    private func blocks(_ markup: any Markup) -> [Block] {
        switch markup {
        case let heading as Heading: return [.heading(heading.level, text(heading))]
        case let code as CodeBlock:
            let text = formulas.original(code.code)
            let language = code.language?.split(separator: " ").first.map { $0.lowercased() } ?? ""
            return [.code(language: language, text.hasSuffix("\n") ? String(text.dropLast()) : text)]
        case let quote as BlockQuote: return [self.quote(quote)]
        case let list as UnorderedList: return [.list(.init(start: nil, items: items(list)))]
        case let list as OrderedList: return [.list(.init(start: Int(list.startIndex), items: items(list)))]
        case let table as Markdown.Table: return [.table(self.table(table))]
        case is ThematicBreak: return [.line]
        case let html as HTMLBlock:
            let text = Self.withoutKnownTags(formulas.original(html.rawHTML)).trimmingCharacters(in: .newlines)
            return text.isEmpty ? [] : [.text(AttributedString(text))]
        default: return paragraphs(pieces(markup))
        }
    }

    private func items(_ list: any Markup) -> [Block.List.Item] {
        list.children.compactMap { $0 as? ListItem }.map { item in
            .init(blocks: item.children.flatMap { blocks($0) }, isDone: item.checkbox.map { $0 == .checked })
        }
    }

    /// `> [!NOTE]`
    private func quote(_ quote: BlockQuote) -> Block {
        var inside = quote.children.flatMap { blocks($0) }
        guard case .text(let text)? = inside.first else { return .quote(nil, inside) }
        let words = String(text.characters)
        guard let mark = words.prefixMatch(of: #/\[!(\w+)\][ \t]*(\n|$)/#),
            let callout = Block.Callout(rawValue: mark.1.lowercased())
        else { return .quote(nil, inside) }
        let rest = text.characters.index(text.startIndex, offsetBy: mark.0.count)
        inside[0] = .text(AttributedString(text[rest...]))
        return .quote(callout, rest == text.endIndex ? Array(inside.dropFirst()) : inside)
    }

    private func table(_ table: Markdown.Table) -> Block.Table {
        let head = table.head.children.map { text($0) }
        let alignments = head.indices.map { column -> Block.Table.Alignment in
            switch table.columnAlignments.indices.contains(column) ? table.columnAlignments[column] : nil {
            case .center: .center
            case .right: .trailing
            default: .leading
            }
        }
        let rows = table.body.children.map { row in
            let cells = row.children.prefix(head.count).map { text($0) }
            return cells + Array(repeating: AttributedString(), count: head.count - cells.count)
        }
        return .init(alignments: alignments, head: head, rows: rows)
    }

    // MARK: Text

    /// Formulas and pictures in a paragraph become blocks between its text.
    private enum Piece {
        case text(AttributedString)
        case block(Block)
    }

    private func paragraphs(_ pieces: [Piece]) -> [Block] {
        var (blocks, text) = ([Block](), AttributedString())
        func finish() {
            let words = text.characters
            let start = words.firstIndex { !$0.isWhitespace } ?? words.endIndex
            let end = words.lastIndex { !$0.isWhitespace }.map { words.index(after: $0) } ?? words.endIndex
            if start < end { blocks.append(.text(AttributedString(text[start..<end]))) }
            text = AttributedString()
        }
        for piece in pieces {
            switch piece {
            case .text(let more): text += more
            case .block(let block):
                finish()
                blocks.append(block)
            }
        }
        finish()
        return blocks
    }

    /// Where there is no room for a block.
    private func text(_ markup: any Markup) -> AttributedString {
        pieces(markup).reduce(into: AttributedString()) { all, piece in
            switch piece {
            case .text(let text): all += text
            case .block(.formula(let tex)): all += Self.code(tex, [])
            case .block(.picture(_, let title)): all += AttributedString(title)
            case .block: break
            }
        }
    }

    private func pieces(_ markup: any Markup, _ style: InlinePresentationIntent = []) -> [Piece] {
        markup.children.flatMap { piece($0, style) }
    }

    private func piece(_ markup: any Markup, _ style: InlinePresentationIntent) -> [Piece] {
        switch markup {
        case let text as Markdown.Text: return words(text.string, style)
        case is SoftBreak, is LineBreak: return [.text(AttributedString("\n"))]
        case let code as InlineCode: return [.text(Self.code(formulas.original(code.code), style))]
        case is Emphasis: return pieces(markup, style.union(.emphasized))
        case let strong as Strong:
            // `__init__` is a name in a program.
            if isName(strong) { return words("__" + strong.plainText + "__", style) }
            return pieces(markup, style.union(.stronglyEmphasized))
        case is Strikethrough: return pieces(markup, style.union(.strikethrough))
        case let link as Markdown.Link: return self.link(link, style)
        case let image as Markdown.Image:
            let title = formulas.original(image.plainText)
            guard let url = Self.webAddress(formulas.original(image.source ?? "")) else {
                return [.text(Self.styled(title, style))]
            }
            return [.block(.picture(url, title: title))]
        case let html as InlineHTML:
            let text = Self.withoutKnownTags(formulas.original(html.rawHTML))
            return text.isEmpty ? [] : [.text(Self.styled(text, style))]
        default: return pieces(markup, style)
        }
    }

    private func words(_ text: String, _ style: InlinePresentationIntent) -> [Piece] {
        Formulas.pieces(text).compactMap { piece in
            switch piece {
            case .text(let text): return .text(Self.styled(text, style))
            case .mark(let number):
                guard formulas.all.indices.contains(number) else { return nil }
                let formula = formulas.all[number]
                return formula.isOwnLine ? .block(.formula(formula.tex)) : .text(Self.code(formula.tex, style))
            }
        }
    }

    /// Only the web opens with a click. Otherwise the address is shown.
    private func link(_ link: Markdown.Link, _ style: InlinePresentationIntent) -> [Piece] {
        let address = formulas.original(link.destination ?? "")
        let inside = pieces(link, style)
        guard let url = Self.webAddress(address) else {
            return inside + (address.isEmpty ? [] : [.text(Self.styled(" (\(address.showingHidden))", style))])
        }
        let words = inside.map { if case .text(let text) = $0 { String(text.characters) } else { "" } }.joined()
        let linked = inside.map { piece -> Piece in
            guard case .text(var text) = piece else { return piece }
            text.link = url
            return .text(text)
        }
        guard let host = url.host(), url.user() != nil || Self.names(words, otherThan: host) else { return linked }
        return linked + [.text(Self.styled(" (\(host))", style))]
    }

    /// Whether a text has an address in it that is not at this host. It would
    /// say that the link goes somewhere else than it does.
    private static func names(_ text: String, otherThan host: String) -> Bool {
        func plain(_ host: some StringProtocol) -> String {
            let host = host.lowercased()
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        // What cannot be seen must not keep an address from being found.
        let seen = String(
            String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.generalCategory != .format }))
        return seen.split(whereSeparator: \.isWhitespace).contains { word in
            let scheme = word.range(of: "://")
            let place = word[(scheme?.upperBound ?? word.startIndex)...].prefix { !"/?#\\".contains($0) }
            if scheme != nil, plain(place.replacing(#/:\d*$/#, with: "")) != plain(host) { return true }
            return hosts(in: place).contains { plain($0) != plain(host) }
        }
    }

    /// In one pass. A search that begins anew at each letter takes seconds for a
    /// long word.
    private static func hosts(in text: Substring) -> [String] {
        text.split { !($0.isLetter || $0.isNumber || "-.。．｡".contains($0)) }.flatMap { word in
            word.split(omittingEmptySubsequences: false) { ".。．｡".contains($0) }.split(whereSeparator: \.isEmpty)
        }.compactMap { parts -> String? in
            // "1.5" and "e.g" are none.
            let end = parts.lastIndex { $0.first?.isLetter == true && $0.count > 1 }
            guard let end, end > parts.startIndex else { return nil }
            return parts[...end].joined(separator: ".")
        } + text.matches(of: #/\d{1,3}(\.\d{1,3}){3}/#).map { String($0.0) }
    }

    private func isName(_ strong: Strong) -> Bool {
        guard let start = strong.range?.lowerBound, lines.indices.contains(start.line - 1) else { return false }
        return lines[start.line - 1].utf8.dropFirst(start.column - 1).starts(with: "__".utf8)
            && strong.plainText.wholeMatch(of: #/\w+/#) != nil
    }

    private static func styled(_ text: String, _ style: InlinePresentationIntent) -> AttributedString {
        var text = AttributedString(text)
        if !style.isEmpty { text.inlinePresentationIntent = style }
        return text
    }
    private static func code(_ text: String, _ style: InlinePresentationIntent) -> AttributedString {
        styled(text, style.union(.code))
    }

    private static func webAddress(_ text: String) -> URL? {
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()),
            url.host()?.isEmpty == false
        else { return nil }
        return url
    }

    /// The tags that answers use and that mean nothing here. Anything else stays
    /// to be seen, so that no text is lost.
    private static func withoutKnownTags(_ html: String) -> String {
        html.replacing(#/<br\s*/?>/#.ignoresCase(), with: "\n")
            .replacing(
                #/</?(details|summary|kbd|mark|sub|sup|ins|wbr|abbr|small|u|s|p|div|span|b|i|center)(\s+open)?\s*/?>/#
                    .ignoresCase(), with: "")
    }
}
