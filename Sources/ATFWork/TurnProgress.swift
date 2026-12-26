import SwiftUI

// Count overlapping calls once within each category.
struct PhaseTimer {
    private var active = Set<String>()
    private var since: Date?
    private var total: TimeInterval?

    mutating func change(_ id: String, running: Bool, at now: Date) {
        if running {
            if active.isEmpty { since = now }
            active.insert(id)
        } else if active.remove(id) != nil, active.isEmpty {
            total = duration(at: now)
            since = nil
        }
    }

    func duration(at now: Date) -> TimeInterval? {
        guard let since else { return total }
        return (total ?? 0) + max(0, now.timeIntervalSince(since))
    }
}

struct TurnProgress {
    var streamingReplies = Set<UUID>()
    private(set) var starts: [String: Date] = [:]
    private(set) var ends: [String: Date] = [:]
    private(set) var thinking = PhaseTimer()
    private(set) var calls = PhaseTimer()
    var liveActivities = Set<UUID>()
    let started = Date()
    private var idleSince: Date?
    var statusStart: Date {
        active.last.flatMap { starts[$0.id] } ?? idleSince ?? started
    }
    private var baseline: TokenCounts?
    private(set) var usage: TokenCounts?
    private(set) var context: String?
    private var tools = Set<String>()
    private var active: [(id: String, label: String)] = []
    var toolCount: Int { tools.count }
    var status: String { active.last?.label ?? "等待响应…" }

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

    mutating func change(_ id: String, label: String?, tool: Bool, reasoning: Bool = false, at now: Date = Date()) {
        if label != nil {
            if starts[id] == nil { starts[id] = now }
        } else {
            ends[id] = now
        }
        if reasoning { thinking.change(id, running: label != nil, at: now) }
        if tool { calls.change(id, running: label != nil, at: now) }
        if tool { tools.insert(id) }
        active.removeAll { $0.id == id }
        if let label { active.append((id, label)) }
        if active.isEmpty { idleSince = now }
    }
}

struct TurnStatus: View {
    let progress: TurnProgress
    let waiting: Bool

    var body: some View {
        TimelineView(.periodic(from: progress.started, by: 1)) { clock in
            let now = clock.date
            let elapsed = Message.durationLabel(now.timeIntervalSince(progress.started))
            let title = Text(waiting ? "等待批准…" : progress.status + " " + Message.durationLabel(now.timeIntervalSince(progress.statusStart)))
                .monospacedDigit().lineLimit(1).truncationMode(.middle)
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { title; metrics(elapsed, at: now) }.fixedSize()
                    VStack(alignment: .leading, spacing: 4) { title; metrics(elapsed, at: now) }
                }
            }
            .foregroundStyle(.secondary)
            .help(details(elapsed))
        }
    }

    private func metrics(_ elapsed: String, at now: Date) -> some View {
        var parts = ["本轮 " + elapsed]
        if let thinking = progress.thinking.duration(at: now) {
            parts.append("思考累计 " + Message.durationLabel(thinking))
        }
        if let calls = progress.calls.duration(at: now) {
            parts.append("工具累计 " + Message.durationLabel(calls))
        }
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
