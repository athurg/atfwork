import SwiftUI

struct TokenCounts: Codable, Equatable, Sendable {
    let inputTokens, cachedInputTokens, outputTokens, reasoningOutputTokens, totalTokens: Int
    let cacheWriteInputTokens: Int?
    var writes: Int { cacheWriteInputTokens ?? 0 }
}

struct TokenReport: Decodable, Equatable, Sendable {
    let total, last: TokenCounts
    var modelContextWindow: Int? = nil
}

struct SessionUsage: Codable, Equatable, Sendable {
    let total: TokenCounts
    let dollars: Double?
    let approximateHistory: Bool

    // Standard text rates in USD per million, 30-minute cache writes.
    // https://developers.openai.com/api/docs/pricing
    private static func rates(_ model: String) -> (input: Double, read: Double, write: Double, output: Double)? {
        switch model.lowercased() {
        case "gpt-6.3-astra", "gpt-6.2-astra": (8, 0.40, 10, 40)
        case "gpt-6-astra": (10, 1, 12.5, 50)
        case "gpt-6.2-sol", "gpt-6.1-sol": (2, 0.10, 2.5, 10)
        case "gpt-6-sol": (2, 0.20, 2.5, 10)
        case "gpt-6.1-terra": (1, 0.05, 1.25, 5)
        case "gpt-6-luna": (0.10, 0.01, 0.125, 0.50)
        case "gpt-5.6-luna": (0.20, 0.02, 0.20, 1.20)
        default: nil
        }
    }

    static func update(_ previous: Self?, report: TokenReport, model: String) -> Self {
        let total = report.total
        if let previous, total.totalTokens <= previous.total.totalTokens { return previous }
        let old = previous?.total
        let inputs = total.inputTokens - (old?.inputTokens ?? 0)
        let outputs = total.outputTokens - (old?.outputTokens ?? 0)
        let reads = total.cachedInputTokens - (old?.cachedInputTokens ?? 0)
        let writes = total.writes - (old?.writes ?? 0)
        let estimated = previous?.approximateHistory == true || inputs != report.last.inputTokens ||
            outputs != report.last.outputTokens
        guard let rates = rates(model), previous == nil || previous?.dollars != nil,
              min(inputs, outputs, reads, writes) >= 0, reads + writes <= inputs else {
            return Self(total: total, dollars: nil, approximateHistory: estimated)
        }
        // The threshold applies to one request, never to the running session total.
        let long = report.last.inputTokens > 272_000 && model.lowercased() != "gpt-5.6-luna"
        let inputCost = Double(inputs - reads - writes) * rates.input +
            Double(reads) * rates.read + Double(writes) * rates.write
        let outputCost = Double(outputs) * rates.output
        let cost = (inputCost * (long ? 2 : 1) + outputCost * (long ? 1.5 : 1)) / 1_000_000
        return Self(total: total, dollars: (previous?.dollars ?? 0) + cost, approximateHistory: estimated)
    }
}

enum UsageFormat {
    static func tokens(_ count: Int) -> String {
        count < 1000 ? String(count) : compact(Double(count))
    }

    static func dollars(_ cost: Double?) -> String {
        guard let cost else { return "暂无定价" }
        if cost > 0 && cost < 0.000001 { return "< $0.000001" }
        return "≈ $" + compact(cost)
    }

    private static func compact(_ value: Double) -> String {
        let suffixes = ["", "K", "M", "B", "T"]
        var number = value
        var index = 0
        while number >= 999.995 && index < suffixes.count - 1 {
            number /= 1000
            index += 1
        }
        let digits = index > 0 || value >= 1 ? 2 : (value >= 0.01 ? 4 : 6)
        let style = FloatingPointFormatStyle<Double>.number.locale(Locale(identifier: "en_US_POSIX"))
            .grouping(.never).precision(.fractionLength(0...digits)).rounded(rule: .toNearestOrAwayFromZero)
        return number.formatted(style) + suffixes[index]
    }
}

struct UsageFooter: View {
    let usage: SessionUsage

    var body: some View {
        let t = usage.total
        let counts = "输入 \(UsageFormat.tokens(t.inputTokens))（缓存命中 \(UsageFormat.tokens(t.cachedInputTokens))）· 输出 \(UsageFormat.tokens(t.outputTokens))"
        let summary = "\(UsageFormat.tokens(t.totalTokens)) Tokens · API \(UsageFormat.dollars(usage.dollars))"
        let cost = usage.dollars.map { String(format: "$%.8f", $0) } ?? "暂无定价"
        ViewThatFits(in: .horizontal) {
            Text(verbatim: counts + " · " + summary).fixedSize()
            VStack(spacing: 2) {
                Text(verbatim: counts)
                Text(verbatim: summary)
            }
        }
        .font(.system(size: 10)).monospacedDigit()
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 10)
        .padding(.bottom, 5)
        .help("总计 \(t.totalTokens.formatted()) Tokens · API 估算 \(cost)\n" +
              "输入 \(t.inputTokens.formatted())，含缓存命中 \(t.cachedInputTokens.formatted())、写入 \(t.writes.formatted())。\n" +
              "输出 \(t.outputTokens.formatted())，含推理 \(t.reasoningOutputTokens.formatted())。\n按 API 标准文本价格估算，缓存写入按 30 分钟计，不含快速模式加价和工具费。订阅实际扣费以账单为准。" +
              (usage.approximateHistory ? "\n缺少逐次明细的历史用量按首次收到该部分统计时的模型和费率估算。" : ""))
    }
}
