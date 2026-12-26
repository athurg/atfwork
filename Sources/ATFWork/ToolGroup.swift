import SwiftUI

struct TranscriptBlock: Identifiable {
    private(set) var items: [Message]
    var first: Message { items[0] }
    var id: UUID { first.id }
    var commandsOnly: Bool { items.allSatisfy { $0.toolKind == .command } }

    var timing: Message {
        var result = first
        let ends = items.compactMap { item -> Date? in
            guard let start = item.timestamp, let duration = item.itemDuration else { return nil }
            return start.addingTimeInterval(duration)
        }
        if ends.count == items.count, let start = first.timestamp, let end = ends.max() {
            result.itemDuration = end.timeIntervalSince(start)
        } else {
            result.itemDuration = nil
        }
        result.elapsed = items.last?.elapsed
        result.toolDuration = items.last?.toolDuration
        result.thinkingDuration = items.last?.thinkingDuration
        return result
    }

    static func group(_ messages: [Message]) -> [Self] {
        var blocks: [Self] = []
        for message in messages {
            if message.kind == .activity, blocks.last?.first.kind == .activity {
                blocks[blocks.count - 1].items.append(message)
            } else {
                blocks.append(Self(items: [message]))
            }
        }
        return blocks
    }
}

extension Message {
    // Older archives recorded only the display text and command output.
    var toolKind: ToolKind {
        if let tool { return tool }
        if detail.contains(" · 退出码 ") { return .command }
        if text.hasPrefix("文件变更 · ") { return .files }
        if text.hasPrefix("自动审批 · ") { return .review }
        if text == "搜索" { return .search }
        return .tool
    }
}

private extension ToolKind {
    var icon: String {
        switch self {
        case .command: "terminal"
        case .files: "doc.text"
        case .search: "magnifyingglass"
        case .review: "checkmark.shield"
        case .tool: "wrench.and.screwdriver"
        }
    }
}

struct ToolGroup: View {
    let block: TranscriptBlock
    let active: Bool
    let liveActivities: Set<UUID>
    private var running: Bool { block.items.contains { liveActivities.contains($0.id) } }
    @State private var expanded: Bool?
    private var isOpen: Bool { expanded ?? (active || running) }

    var body: some View {
        if block.items.count == 1 {
            ToolRow(message: block.first, running: running)
        } else {
            VStack(alignment: .leading, spacing: 9) {
                Button { expanded = !isOpen } label: {
                    HStack(spacing: 7) {
                        Image(systemName: block.commandsOnly ? "terminal" : "wrench.and.screwdriver")
                            .frame(width: 16)
                        Text(block.commandsOnly ? "执行了 \(block.items.count) 条命令" : "调用了 \(block.items.count) 次工具")
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .medium))
                        if !isOpen {
                            MessageTime(message: block.timing, running: running)
                        }
                    }
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).hoverBackground()
                if isOpen {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(block.items) { ToolRow(message: $0, running: liveActivities.contains($0.id)) }
                    }
                    .padding(.leading, 16)
                    .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 1) }
                    .padding(.leading, 8)
                }
            }
        }
    }
}

private struct ToolRow: View {
    let message: Message
    let running: Bool
    @State private var open = false
    @State private var hovered = false

    private var title: String {
        switch message.toolKind {
        case .command:
            let prefix = message.detail.contains(" · 退出码 ") ? "已运行 " : "命令 "
            return prefix + message.text
        case .search: return "搜索 " + message.detail
        default: return message.text
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { open.toggle() } label: {
                HStack(spacing: 7) {
                    Image(systemName: message.toolKind.icon).frame(width: 16)
                    Text(verbatim: title).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    MessageTime(message: message, running: running).fixedSize()
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.caption2).opacity(hovered || open ? 1 : 0)
                }
                .font(.system(size: 14))
                .foregroundStyle(hovered ? Color.primary : Color.secondary)
                .frame(minHeight: 23)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).hoverBackground()
            .onHover { hovered = $0 }
            .help(open ? "收起详情" : "查看详情")
            if open {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top) {
                        Text(verbatim: message.text).frame(maxWidth: .infinity, alignment: .leading)
                        CopyButton(text: message.text)
                    }
                    if !message.detail.isEmpty {
                        Divider()
                        Text(verbatim: message.detail)
                    }
                }
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .padding(12)
                .background(.quinary, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}
