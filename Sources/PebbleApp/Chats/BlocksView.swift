import PebbleKit
import SwiftUI

/// An answer, block by block. Finished blocks stay equal and are not drawn again.
struct BlocksView: View {
    let blocks: [Block]
    var body: some View {
        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in BlockView(block: block).equatable() }
    }
}

private struct BlockView: View, Equatable {
    let block: Block

    var body: some View {
        switch block {
        case .text(let text): prose(text)
        case .heading(let level, let text):
            prose(text).font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                .accessibilityAddTraits(.isHeader)
        case .code(let language, let code): CodeView(language: language, code: code)
        case .formula(let tex): CodeView(language: "formula", code: tex)
        case .picture(let url, let title): PictureView(url: url, title: title)
        case .quote(let callout, let inside):
            VStack(alignment: .leading, spacing: 8) {
                if let callout {
                    Label(callout.rawValue.capitalized, systemImage: callout.symbol).font(.headline)
                }
                AnyView(BlocksView(blocks: inside))
            }
            .padding(.leading, 14)
            .overlay(alignment: .leading) { Capsule().fill(.quaternary).frame(width: 3) }
        case .list(let list): ListView(list: list)
        case .table(let table): TableView(table: table)
        case .line: Divider()
        }
    }

    private func prose(_ text: AttributedString) -> some View {
        Text(text).textSelection(.enabled).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ListView: View {
    let list: Block.List

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(list.items.enumerated()), id: \.offset) { place, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let isDone = item.isDone {
                        Image(systemName: isDone ? "checkmark.square" : "square")
                            .accessibilityLabel(isDone ? "Done" : "Not done")
                    } else {
                        // The first number comes from the text and can be as large as it likes.
                        Text(verbatim: list.start.map { "\($0 &+ place)." } ?? "•").monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 6) { AnyView(BlocksView(blocks: item.blocks)) }
                }
            }
        }
    }
}

private struct TableView: View {
    let table: Block.Table

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                row(table.head).bold()
                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, cells in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    row(cells)
                }
            }
            .padding(.bottom, 6)
        }
    }

    private func row(_ cells: [AttributedString]) -> some View {
        GridRow {
            ForEach(Array(cells.enumerated()), id: \.offset) { column, cell in
                let side = alignment(column)
                Text(cell).textSelection(.enabled).frame(
                    maxWidth: 320, alignment: Alignment(horizontal: side, vertical: .top)
                )
                .gridColumnAlignment(side)
            }
        }
    }
    private func alignment(_ column: Int) -> HorizontalAlignment {
        switch table.alignments[column] {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

private struct CodeView: View {
    let language: String
    let code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: language.isEmpty ? "code" : language).font(.callout).foregroundStyle(.secondary)
                Spacer()
                CopyButton(text: code).labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            .padding(.horizontal, 12).padding(.top, 8)
            ScrollView(.horizontal) {
                Text(verbatim: code).font(.body.monospaced()).textSelection(.enabled).lineSpacing(3).padding(12)
            }
        }
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
    }
}

/// From another server, which would learn that it was opened. So only after a click.
private struct PictureView: View {
    let url: URL
    let title: String
    @State private var isShown = false

    var body: some View {
        if isShown {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image): image.resizable().scaledToFit().frame(maxHeight: 400)
                case .failure: Warning(text: "The picture could not be loaded.")
                default: ProgressView()
                }
            }
            .accessibilityLabel(title)
        } else {
            Button {
                isShown = true
            } label: {
                Label("Load picture from \(url.host() ?? "")", systemImage: "photo")
            }
            .help(Text(verbatim: title))
        }
    }
}

extension Block.Callout {
    fileprivate var symbol: String {
        switch self {
        case .note: "info.circle"
        case .tip: "lightbulb"
        case .important: "exclamationmark.bubble"
        case .warning: "exclamationmark.triangle"
        case .caution: "exclamationmark.octagon"
        }
    }
}
