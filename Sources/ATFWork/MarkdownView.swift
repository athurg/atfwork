import SwiftUI

// Immutable, so long replies can be parsed away from the main actor.
final class MarkdownDocument: Sendable {
    typealias Block = MarkdownView.Block
    let blocks: [Block]
    let rows: [Range<Int>]
    let sections: [Range<Int>]

    init(_ source: String, directory: String?) {
        let blocks = Self.parse(source, directory: directory)
        self.blocks = blocks
        var rows: [Range<Int>] = []
        var i = 0
        while i < blocks.count {
            var end = i + 1
            if let table = blocks[i].tableID {
                while end < blocks.count && blocks[end].tableID == table { end += 1 }
            }
            rows.append(i..<end)
            i = end
        }
        self.rows = rows
        // Split only between rows so a table keeps a single grid and column widths.
        let sectionSize = 8
        let count = rows.count
        sections = stride(from: 0, to: count, by: sectionSize).map {
            $0..<min($0 + sectionSize, count)
        }
    }

    private static func parse(_ source: String, directory: String?) -> [Block] {
        let base = directory.map { URL(fileURLWithPath: $0, isDirectory: true) }
        guard var parsed = try? AttributedString(markdown: source, baseURL: base) else {
            return [Block(content: AttributedString(source))]
        }
        // AppKit needs standalone URLs when SwiftUI hands off a clicked link.
        for (link, range) in parsed.runs[\.link] {
            guard let link, link.baseURL != nil else { continue }
            parsed[range].link = link.absoluteURL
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
        return result.isEmpty ? [Block(content: AttributedString(source))] : result
    }
}

struct MarkdownView: View, Equatable {
    struct Block: Sendable {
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

        // Chat replies often put both launch links in one paragraph with colored dots.
        var appLinks: [(title: String, url: URL)] {
            var links: [(String, URL)] = []
            for (link, range) in content.runs[\.link] {
                let title = String(content[range].characters)
                if let link {
                    guard link.isFileURL, link.pathExtension.lowercased() == "app" else { return [] }
                    links.append((title, link))
                } else if !title.allSatisfy({ $0.isWhitespace || $0 == "🟠" || $0 == "🔵" }) {
                    return []
                }
            }
            return links
        }

        var standaloneFile: URL? {
            guard let url = content.link, url.isFileURL else { return nil }
            return url
        }
    }

    private let source: String
    private let streaming: Bool
    private let section: Range<Int>?
    private let directory: String?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source == rhs.source && lhs.directory == rhs.directory && lhs.streaming == rhs.streaming && lhs.section == rhs.section
    }

    @State private var openError: String?

    private func openFile(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            openError = "文件不存在或无法访问。\n" + url.path
            return
        }
        if url.pathExtension.lowercased() == "app" {
            Task {
                do {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
                    app.unhide()
                    app.activate(options: [.activateAllWindows])
                } catch {
                    openError = error.localizedDescription + "\n" + url.path
                }
            }
        } else if !NSWorkspace.shared.open(url) {
            openError = "系统无法打开该文件。\n" + url.path
        }
    }

    init(_ source: String, directory: String? = nil, streaming: Bool = false, section: Range<Int>? = nil) {
        self.section = section
        self.streaming = streaming
        self.source = source
        self.directory = directory
    }

    // NSArray hashes only by count, which would put every entry in one bucket.
    private static let cache: NSCache<NSString, MarkdownDocument> = {
        let cache = NSCache<NSString, MarkdownDocument>()
        cache.countLimit = 256
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    private static func key(_ source: String, _ directory: String?) -> NSString {
        ((directory ?? "") + "\0" + source) as NSString
    }

    static func cached(_ source: String, directory: String?) -> MarkdownDocument? {
        cache.object(forKey: key(source, directory))
    }

    static func store(_ document: MarkdownDocument, for source: String, directory: String?) {
        cache.setObject(document, forKey: key(source, directory),
                        cost: source.utf8.count * 4 + document.blocks.count * 1024)
    }

    private var parsedDocument: MarkdownDocument {
        guard !streaming else { return MarkdownDocument(source, directory: directory) }
        if let hit = Self.cached(source, directory: directory) { return hit }
        let result = MarkdownDocument(source, directory: directory)
        Self.store(result, for: source, directory: directory)
        return result
    }

    var blocks: [Block] { parsedDocument.blocks }

    var sections: [Range<Int>] { parsedDocument.sections }

    var body: some View {
        let document = parsedDocument
        rows(document, range: section ?? document.rows.indices)
        .environment(\.openURL, OpenURLAction { url in
            guard url.isFileURL else { return .systemAction }
            openFile(url)
            return .handled
        })
        .alert("打开失败", isPresented: Binding(get: { openError != nil }, set: { if !$0 { openError = nil } })) {
            Button("好") { openError = nil }
        } message: { Text(openError ?? "") }
    }

    private func rows(_ document: MarkdownDocument, range: Range<Int>) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(document.rows[range], id: \.lowerBound) { row in
                let block = document.blocks[row.lowerBound]
                if block.tableID != nil {
                    tableView(Array(document.blocks[row]))
                } else if block.divider {
                    Divider()
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        if !block.prefix.isEmpty { Text(block.prefix).foregroundStyle(.secondary) }
                        if let language = block.language {
                            let code = String(block.content.characters)
                            if ["mermaid", "mmd"].contains(language.lowercased()) {
                                if streaming {
                                    Label("正在生成 Mermaid 图表…", systemImage: "flowchart")
                                        .foregroundStyle(.secondary)
                                        .padding(12)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(.quinary, in: RoundedRectangle(cornerRadius: 10))
                                } else {
                                    MermaidBlock(code: code)
                                }
                            } else {
                                VStack(alignment: .leading) {
                                    HStack {
                                        Text(language).foregroundStyle(.secondary)
                                        Spacer()
                                        CopyButton(text: code)
                                    }
                                    ScrollView(.horizontal) { Text(verbatim: code).font(.system(.body, design: .monospaced)) }
                                }.padding(12).background(.quinary, in: RoundedRectangle(cornerRadius: 10))
                            }
                        } else if !block.appLinks.isEmpty {
                            let links = block.appLinks
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 10) { launchButtons(links) }.fixedSize()
                                VStack(alignment: .leading, spacing: 7) { launchButtons(links) }
                            }
                            .textSelection(.disabled)
                        } else if let file = block.standaloneFile {
                            Button { openFile(file) } label: {
                                Label {
                                    Text(verbatim: String(block.content.characters))
                                } icon: {
                                    Image(systemName: "arrow.up.forward.app")
                                }
                            }
                            .buttonStyle(.link).hoverBackground()
                            .textSelection(.disabled)
                            .help(file.path)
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

    private func launchButtons(_ links: [(title: String, url: URL)]) -> some View {
        ForEach(links.indices, id: \.self) { index in
            let link = links[index]
            let restart = link.url.lastPathComponent == "RestartATFWorkDev.app"
            Button { openFile(link.url) } label: {
                Label {
                    Text(verbatim: link.title)
                } icon: {
                    Image(systemName: restart ? "arrow.clockwise" : "arrow.up.forward.app")
                        .foregroundStyle(restart ? Color.orange : Color.blue)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .hoverBackground(1)
            .overlay { LinkCursor() }
            .help(restart ? "先退出开发版再启动，正在执行的开发版任务会停止" : link.url.path)
        }
    }

    private func tableView(_ cells: [Block]) -> some View {
        let rows = cells.indices.filter { $0 == 0 || cells[$0].rowID != cells[$0 - 1].rowID }
        let ranges = Array(zip(rows, rows.dropFirst() + [cells.endIndex]).map { $0..<$1 })
        return ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                ForEach(ranges, id: \.lowerBound) { row in
                    GridRow {
                        ForEach(row, id: \.self) { i in
                            Text(cells[i].content).fontWeight(cells[i].header ? .bold : .regular)
                        }
                    }
                }
            }.padding(10).background(.quinary, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

private struct LinkCursor: NSViewRepresentable {
    final class CursorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func resetCursorRects() { addCursorRect(visibleRect, cursor: .pointingHand) }
    }

    func makeNSView(context: Context) -> CursorView { CursorView() }
    func updateNSView(_ nsView: CursorView, context: Context) {}
}
