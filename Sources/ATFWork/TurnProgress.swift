import SwiftUI

struct TurnProgress {
    var streamingReplies = Set<UUID>()
    let started = Date()
    private var baseline: TokenCounts?
    private(set) var usage: TokenCounts?
    private(set) var context: String?
    private var tools = Set<String>()
    private var active: [(id: String, label: String)] = []
    var toolCount: Int { tools.count }
    var status: String { active.last?.label ?? "正在思考…" }

    init(baseline: TokenCounts?) { self.baseline = baseline }

    mutating func update(_ report: TokenReport, replay: Bool) {
        let t = report.total
        if let window = report.modelContextWindow, window > 0 {
            let percent = Double(report.last.totalTokens) / Double(window) * 100
            context = "上下文约 \(Int(min(100, max(0, percent)).rounded()))%"
        }
        if replay {
            if t.totalTokens >= (baseline?.totalTokens ?? 0) { baseline = t }
            return
        }
        let b = baseline
        let total = t.totalTokens - (b?.totalTokens ?? 0)
        guard total > (usage?.totalTokens ?? 0) else { return }
        usage = TokenCounts(inputTokens: t.inputTokens - (b?.inputTokens ?? 0),
                            cachedInputTokens: t.cachedInputTokens - (b?.cachedInputTokens ?? 0),
                            outputTokens: t.outputTokens - (b?.outputTokens ?? 0),
                            reasoningOutputTokens: t.reasoningOutputTokens - (b?.reasoningOutputTokens ?? 0),
                            totalTokens: total, cacheWriteInputTokens: t.writes - (b?.writes ?? 0))
    }

    mutating func change(_ id: String, label: String?, tool: Bool) {
        if tool { tools.insert(id) }
        active.removeAll { $0.id == id }
        if let label { active.append((id, label)) }
    }
}

struct TurnStatus: View {
    let progress: TurnProgress
    let waiting: Bool

    var body: some View {
        TimelineView(.periodic(from: progress.started, by: 1)) { clock in
            let seconds = max(0, Int(clock.date.timeIntervalSince(progress.started)))
            let elapsed = seconds < 60 ? "\(seconds) 秒" : "\(seconds / 60) 分 \(seconds % 60) 秒"
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { title; metrics(elapsed) }.fixedSize()
                    VStack(alignment: .leading, spacing: 4) { title; metrics(elapsed) }
                }
            }
            .foregroundStyle(.secondary)
            .help(details(elapsed))
        }
    }

    private var title: some View {
        Text(waiting ? "等待批准…" : progress.status).lineLimit(1).truncationMode(.middle)
    }

    private func metrics(_ elapsed: String) -> some View {
        var parts = [elapsed]
        if let usage = progress.usage { parts.append("\(UsageFormat.tokens(usage.totalTokens)) Tokens") }
        if progress.toolCount > 0 { parts.append("工具 \(progress.toolCount) 次") }
        if let context = progress.context { parts.append(context) }
        return Text(parts.joined(separator: " · ")).font(.caption).monospacedDigit()
    }

    private func details(_ elapsed: String) -> String {
        var lines = ["本轮用时 \(elapsed) · 工具调用 \(progress.toolCount) 次"]
        if let t = progress.usage {
            lines += ["输入 \(t.inputTokens)（其中缓存命中 \(t.cachedInputTokens)）",
                      "输出 \(t.outputTokens)（其中推理 \(t.reasoningOutputTokens)）",
                      "本轮合计 \(t.totalTokens) Tokens（按请求更新）"]
        } else { lines.append("等待本轮 Token 用量上报") }
        if let context = progress.context { lines.append(context + "（按最近一次请求估算）") }
        return lines.joined(separator: "\n")
    }
}
