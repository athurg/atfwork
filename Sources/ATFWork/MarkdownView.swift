import SwiftUI

struct MarkdownView: View {
    struct Block {
        var content: AttributedString
        var heading: Int?
        var prefix = ""
        var depth = 0
        var quoted = false
        var language: String?
        var divider = false
        var tableID: Int?
        var rowID: Int?
        var header = false
    }

    let blocks: [Block]

    init(_ source: String) {
        guard let parsed = try? AttributedString(markdown: source) else {
            blocks = [Block(content: AttributedString(source))]
            return
        }
        var result: [Block] = []
        for (intent, range) in parsed.runs[\.presentationIntent] {
            var block = Block(content: AttributedString(parsed[range]))
            var ordinal = 1
            for component in intent?.components ?? [] {
                switch component.kind {
                case .header(let level): block.heading = level
                case .blockQuote: block.quoted = true
                case .listItem(let number): ordinal = number
                case .orderedList, .unorderedList:
                    if block.depth == 0 {
                        block.prefix = component.kind == .orderedList ? "\(ordinal)." : "•"
                    }
                    block.depth += 1
                case .codeBlock(let language): block.language = language ?? ""
                case .thematicBreak: block.divider = true
                case .table: block.tableID = component.identity
                case .tableHeaderRow: block.header = true; block.rowID = component.identity
                case .tableRow: block.rowID = component.identity
                default: break
                }
            }
            result.append(block)
        }
        blocks = result.isEmpty ? [Block(content: AttributedString(source))] : result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(blocks.indices, id: \.self) { index in
                let block = blocks[index]
                if let table = block.tableID {
                    if index == 0 || blocks[index - 1].tableID != table {
                        tableView(blocks.filter { $0.tableID == table })
                    }
                } else if block.divider {
                    Divider()
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        if !block.prefix.isEmpty { Text(block.prefix).foregroundStyle(.secondary) }
                        if let language = block.language {
                            let code = String(block.content.characters)
                            VStack(alignment: .leading) {
                                HStack {
                                    Text(language).foregroundStyle(.secondary)
                                    Spacer()
                                    CopyButton(text: code)
                                }
                                ScrollView(.horizontal) { Text(verbatim: code).font(.system(.body, design: .monospaced)) }
                            }.padding(12).background(.quinary, in: RoundedRectangle(cornerRadius: 10))
                        } else if let level = block.heading {
                            Text(block.content).font(.system(size: max(16, 26 - CGFloat(level) * 2), weight: .bold))
                        } else {
                            Text(block.content).lineSpacing(4)
                        }
                    }
                    .padding(.leading, CGFloat(max(0, block.depth - 1)) * 18 + (block.quoted ? 12 : 0))
                    .overlay(alignment: .leading) {
                        if block.quoted { Rectangle().fill(.tertiary).frame(width: 3) }
                    }
                }
            }
        }
    }

    private func tableView(_ cells: [Block]) -> some View {
        let rows = cells.indices.filter { $0 == 0 || cells[$0].rowID != cells[$0 - 1].rowID }
        return ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                ForEach(rows, id: \.self) { start in
                    GridRow {
                        ForEach(cells.indices.filter { cells[$0].rowID == cells[start].rowID }, id: \.self) { i in
                            Text(cells[i].content).fontWeight(cells[i].header ? .bold : .regular)
                        }
                    }
                }
            }.padding(10).background(.quinary, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
