import Foundation

enum ToolKind: String, Codable, Sendable {
    case command, files, search, review, tool
}

enum Event: Equatable, Sendable {
    case thread(String), reply(String, String), activity(String, String, String, ToolKind = .tool)
    case quota(Quota?)
    case usage(TokenReport, String, replay: Bool)
    case phase(String, String?, tool: Bool, reasoning: Bool = false)
    case delta(String, String)
    case failure(String), complete
    case ready(TurnWriter, String, String), inserted(String?)

    case approval(Approval), models([ModelOption], String?, String?, String?, String?)

    static func item(_ item: JSON) -> Event? {
        guard let id = item["id"] as? String else { return nil }
        let status = item["status"] as? String ?? ""
        switch item["type"] as? String {
        case "agentMessage": return (item["text"] as? String).map { .reply(id, $0) }
        case "commandExecution":
            let command = item["command"] as? String ?? "命令"
            let output = item["aggregatedOutput"] as? String ?? ""
            let code = (item["exitCode"] as? Int).map { " · 退出码 \($0)" } ?? ""
            return .activity(id, command, String(output.prefix(32000)) + code, .command)
        case "fileChange":
            let files = item["changes"] as? [[String: Any]] ?? []
            return .activity(id, "文件变更 · " + status,
                files.map { "\(($0["kind"] as? JSON)?["type"] ?? "")  \($0["path"] ?? "")" }.joined(separator: "\n"), .files)
        case "mcpToolCall", "dynamicToolCall":
            return .activity(id, item["tool"] as? String ?? "工具调用", status)
        case "webSearch": return .activity(id, "搜索", item["query"] as? String ?? "", .search)
        default: return nil
        }
    }
}

typealias JSON = [String: Any]

struct Quota: Decodable, Equatable, Sendable {
    struct Window: Decodable, Equatable, Sendable {
        let usedPercent: Int
        let windowDurationMins: Int?
        let resetsAt: TimeInterval?

        var remaining: Int { 100 - min(100, max(0, usedPercent)) }

        func label(_ fallback: String) -> String {
            guard let minutes = windowDurationMins, minutes > 0 else { return fallback }
            if minutes % 1440 == 0 { return "\(minutes / 1440) 天" }
            if minutes % 60 == 0 { return "\(minutes / 60) 小时" }
            return "\(minutes) 分钟"
        }
    }

    var primary: Window?
    var secondary: Window?

    func fillingMissing(from previous: Quota?) -> Quota {
        Quota(primary: primary ?? previous?.primary, secondary: secondary ?? previous?.secondary)
    }

    static func parse(_ payload: JSON) -> Quota? {
        let buckets = payload["rateLimitsByLimitId"] as? JSON
        guard let value = (buckets?["codex"] ?? payload["rateLimits"]) as? JSON,
              (value["limitId"] as? String ?? "codex") == "codex",
              let data = try? JSONSerialization.data(withJSONObject: value),
              let quota = try? JSONDecoder().decode(Self.self, from: data),
              quota.primary != nil || quota.secondary != nil else { return nil }
        return quota
    }
}

struct ModelOption: Codable, Sendable, Equatable, Identifiable {
    struct Level: Codable, Sendable, Equatable { let reasoningEffort: String }
    let model, displayName, defaultReasoningEffort: String
    let supportedReasoningEfforts: [Level]
    let isDefault: Bool
    struct Tier: Codable, Sendable, Equatable { let id: String }
    var serviceTiers: [Tier]?
    var additionalSpeedTiers: [String]?
    var defaultServiceTier: String?
    var supportsFast: Bool {
        if let serviceTiers { return serviceTiers.contains { $0.id == "priority" } }
        return additionalSpeedTiers?.contains("fast") == true
    }
    var id: String { model }
}

struct Options: Codable, Equatable, Sendable {
    var model: String?
    var effort: String?
    var serviceTier: String?
    var automatic = true
}

// Serialize requests and approval replies on the same app-server pipe.
final class TurnWriter: Sendable, Equatable {
    static func == (lhs: TurnWriter, rhs: TurnWriter) -> Bool { lhs === rhs }
    private let pipe: FileHandle
    private let queue = DispatchQueue(label: "ATFWork.turn.input")
    init(_ pipe: FileHandle) { self.pipe = pipe }
    func write(contentsOf data: Data) throws {
        try queue.sync { try pipe.write(contentsOf: data) }
    }
    func close() { queue.sync { try? pipe.close() } }

    static func inputs(_ text: String, _ images: [Attachment]) -> [JSON] {
        var inputs: [JSON] = images.map { ["type": "localImage", "path": $0.url.path] }
        if !text.isEmpty { inputs.insert(["type": "text", "text": text], at: 0) }
        return inputs
    }

    func insert(thread: String, turn: String, message: Message) throws {
        let params: JSON = ["threadId": thread, "expectedTurnId": turn,
                            "input": Self.inputs(message.text, message.images ?? [])]
        try write(contentsOf: Session.line(["method": "turn/steer", "id": 100, "params": params]))
    }
}

struct Codex {
    static var path: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
                ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
    }
    static var executable: String? {
        path.split(separator: ":").map { "\($0)/codex" }.first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
    }

    static func run(home: URL, directory: String, thread: String?, prompt: String?,
                    images: [Attachment] = [], options: Options = Options(),
                    quotaOnly: Bool = false, configEdits: [String: String?] = [:],
                    binary: String? = executable) -> AsyncStream<Event> {
        AsyncStream { stream in
            guard let binary else {
                stream.yield(.failure("找不到 codex，请先安装 Codex CLI。"))
                stream.finish()
                return
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: binary)
            process.currentDirectoryURL = URL(fileURLWithPath: directory)
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = path
            do { try CodexHome(directory: home).configure(&env) }
            catch {
                stream.yield(.failure("无法准备 Codex 独立目录 \(home.path)\n" + error.localizedDescription))
                stream.finish()
                return
            }
            process.environment = env
            process.arguments = ["app-server"]
            let input = Pipe(), output = Pipe(), errors = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = errors
            do { try process.run() }
            catch {
                stream.yield(.failure("无法启动 Codex，请检查工作目录和程序路径。\n" + error.localizedDescription))
                stream.finish()
                return
            }
            stream.onTermination = { _ in
                if process.isRunning { process.terminate() }
            }
            if quotaOnly || !configEdits.isEmpty {
                DispatchQueue.global().asyncAfter(deadline: .now() + 15) { stream.finish() }
            }
            DispatchQueue.global().async {
                _ = errors.fileHandleForReading.readDataToEndOfFile()
            }
            DispatchQueue.global().async {
                let writer = TurnWriter(input.fileHandleForWriting)
                defer {
                    writer.close()
                    stream.finish()
                }
                var rpc = Session(directory: directory, thread: thread, prompt: prompt, images: images,
                                  options: options, quotaOnly: quotaOnly, configEdits: configEdits,
                                  writer: writer, stream: stream)
                do {
                    try rpc.start()
                    var buffer = Data()
                    while true {
                        let chunk = output.fileHandleForReading.availableData
                        guard !chunk.isEmpty else {
                            stream.yield(.failure("Codex 服务意外退出，请检查 CLI 版本与登录状态。"))
                            return
                        }
                        buffer.append(chunk)
                        while let end = buffer.firstIndex(of: 10) {
                            let data = Data(buffer[..<end])
                            buffer.removeSubrange(...end)
                            if try rpc.consume(data) { return }
                        }
                    }
                } catch {
                    stream.yield(.failure("Codex 通信失败："+error.localizedDescription))
                }
            }
        }
    }
}

// A single reader owns protocol state for one turn or catalog lookup.
private struct Session {
    let directory: String
    var thread: String?
    let prompt: String?
    let images: [Attachment]
    let options: Options
    let quotaOnly: Bool
    let configEdits: [String: String?]
    let writer: TurnWriter
    let stream: AsyncStream<Event>.Continuation
    var models: [ModelOption] = []
    var latestQuota: Quota?
    var activeModel: String?
    var turnID: String? {
        didSet {
            if oldValue == nil, let turnID, let thread {
                stream.yield(.ready(writer, thread, turnID))
            }
        }
    }
    var pendingUsage: TokenReport?
    var patches: [String: [JSON]] = [:]

    func send(_ method: String, _ id: Int?, _ params: JSON) throws {
        var request: JSON = ["method": method, "params": params]
        request["id"] = id
        try writer.write(contentsOf: Self.line(request))
    }

    static func line(_ object: JSON) throws -> Data {
        try JSONSerialization.data(withJSONObject: object) + Data([10])
    }

    func start() throws {
        try send("initialize", 1, ["clientInfo": ["name": "atfwork", "version": "1"]])
    }

    var settings: JSON {
        var params: JSON = ["cwd": directory, "approvalPolicy": "on-request",
                            "approvalsReviewer": options.automatic ? "auto_review" : "user"]
        params["model"] = options.model
        params["threadId"] = thread
        return params
    }

    mutating func consume(_ data: Data) throws -> Bool {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? JSON else { return false }
        let p = obj["params"] as? JSON ?? [:]
        if let method = obj["method"] as? String {
            if let id = obj["id"] {
                try request(method, id, p)
                return false
            }
            if let source = p["threadId"] as? String, source != thread { return false }
            switch method {
            case "turn/started":
                turnID = (p["turn"] as? JSON)?["id"] as? String
            case "item/agentMessage/delta":
                if let id = p["itemId"] as? String, let text = p["delta"] as? String, !text.isEmpty {
                    stream.yield(.delta(id, text))
                }
            case "thread/tokenUsage/updated":
                if let usage = p["tokenUsage"] as? JSON,
                   let data = try? JSONSerialization.data(withJSONObject: usage),
                   let report = try? JSONDecoder().decode(TokenReport.self, from: data) {
                    if let activeModel {
                        let source = p["turnId"] as? String
                        if let turnID, let source, source != turnID { return false }
                        stream.yield(.usage(report, activeModel, replay: turnID == nil && source != nil))
                    } else {
                        // Resume may replay the cumulative usage before returning the model.
                        pendingUsage = report
                    }
                }
            case "account/rateLimits/updated":
                if let update = Quota.parse(p) {
                    latestQuota = update.fillingMissing(from: latestQuota)
                    stream.yield(.quota(latestQuota))
                }
            case "item/started", "item/completed":
                if let item = p["item"] as? JSON {
                    let started = method == "item/started"
                    if item["type"] as? String == "reasoning", let id = item["id"] as? String {
                        stream.yield(.phase(id, started ? "正在思考…" : nil, tool: false, reasoning: true))
                        return false
                    }
                    guard let event = Event.item(item) else { return false }
                    switch event {
                    case let .activity(id, name, _, kind):
                        let label: String
                        switch kind {
                        case .command: label = "正在执行命令…"
                        case .files:
                            let path = (item["changes"] as? [JSON])?.first?["path"] as? String
                            label = "正在修改 " + (path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "文件") + "…"
                        case .search: label = "正在搜索网页…"
                        case .tool: label = "正在调用 " + name + "…"
                        case .review: label = "正在审核操作…"
                        }
                        stream.yield(.phase(id, started ? label : nil, tool: true))
                    case let .reply(id, _):
                        stream.yield(.phase(id, started ? "正在生成回复…" : nil, tool: false))
                        if started { return false }
                    default: break
                    }
                    if case let .activity(key, _, _, _) = event, item["type"] as? String == "fileChange" {
                        let changes = item["changes"] as? [JSON] ?? []
                        patches[key] = changes
                    }
                    stream.yield(event)
                }
            case "item/autoApprovalReview/started", "item/autoApprovalReview/completed":
                if let id = p["reviewId"] as? String {
                    stream.yield(.phase("review-"+id, method.hasSuffix("/started") ? "正在审核操作…" : nil, tool: false))
                    let review = p["review"] as? JSON ?? [:]
                    stream.yield(.activity("review-"+id, "自动审批 · "+(review["status"] as? String ?? "审核中"),
                                           review["rationale"] as? String ?? "", .review))
                }
            case "turn/completed":
                let turn = p["turn"] as? JSON ?? [:]
                let error = turn["error"] as? JSON
                stream.yield(turn["status"] as? String == "completed" ? .complete :
                    .failure(error?["message"] as? String ?? "本轮未完成"))
                return true
            default: break
            }
            return false
        }
        if obj["id"] as? Int == 100 {
            if let error = obj["error"] as? JSON {
                stream.yield(.inserted(error["message"] as? String ?? "请求被拒绝"))
            } else {
                stream.yield(.inserted(nil))
            }
            return false
        }
        if obj["id"] as? Int == 6 {
            let config = (obj["result"] as? JSON)?["config"] as? JSON
            stream.yield(.models(models, config?["model"] as? String, config?["model_reasoning_effort"] as? String,
                                 config?["approvals_reviewer"] as? String, config?["service_tier"] as? String))
            return true
        }
        // A slow or unsupported quota lookup must never interrupt a turn.
        if obj["id"] as? Int == 5 {
            let snapshot = Quota.parse(obj["result"] as? JSON ?? [:])
            latestQuota = latestQuota?.fillingMissing(from: snapshot) ?? snapshot
            stream.yield(.quota(latestQuota))
            return quotaOnly
        }
        if let error = obj["error"] as? JSON {
            stream.yield(.failure(error["message"] as? String ?? "Codex 请求失败"))
            return true
        }
        let result = obj["result"] as? JSON ?? [:]
        switch obj["id"] as? Int {
        case 1:
            try send("initialized", nil, [:])
            if !configEdits.isEmpty {
                let edits: [JSON] = configEdits.map { key, value in
                    ["keyPath": key, "value": value.map { $0 as Any } ?? NSNull(), "mergeStrategy": "replace"]
                }
                try send("config/batchWrite", 7, ["edits": edits])
            } else if quotaOnly {
                try send("account/rateLimits/read", 5, ["excludeResetCreditDetails": true])
            } else if prompt == nil {
                try send("model/list", 2, [:])
            } else {
                var params = settings
                params["developerInstructions"] = """
                At the end of each final answer, append a separate last line in this exact format:
                <!--atf-next:ONE SHORT FOLLOW-UP PROMPT-->
                Replace the placeholder with one concrete, useful next message written from the user's
                perspective in their language, under 100 characters, plain text. Do not assume permission
                for sensitive actions. Omit this line when the user requires exact output or a strict format.
                """
                params["sandbox"] = "workspace-write"
                try send(thread == nil ? "thread/start" : "thread/resume", 3, params)
            }
        case 2:
            let rows = result["data"] as? [JSON] ?? []
            models += try JSONDecoder().decode([ModelOption].self, from: JSONSerialization.data(withJSONObject: rows))
            if let cursor = result["nextCursor"] as? String {
                try send("model/list", 2, ["cursor": cursor])
            } else {
                try send("config/read", 6, ["cwd": directory, "includeLayers": false])
            }
        case 7:
            stream.yield(.complete)
            return true
        case 4:
            if let turn = result["turn"] as? JSON { turnID = turn["id"] as? String }
        case 3:
            guard let key = (result["thread"] as? JSON)?["id"] as? String, let prompt else {
                stream.yield(.failure("未收到 Codex 会话 ID"))
                return true
            }
            let model = result["model"] as? String ?? options.model ?? ""
            activeModel = model
            if let pendingUsage {
                stream.yield(.usage(pendingUsage, model, replay: true))
                self.pendingUsage = nil
            }
            thread = key
            stream.yield(.thread(key))
            var params = settings
            params["input"] = TurnWriter.inputs(prompt, images)
            params["effort"] = options.effort
            params["serviceTierForTurn"] = options.serviceTier
            try send("turn/start", 4, params)
            try send("account/rateLimits/read", 5, ["threadId": key, "excludeResetCreditDetails": true])
        default: break
        }
        return false
    }

    func request(_ method: String, _ id: Any, _ p: JSON) throws {
        var yes: JSON = ["decision": "accept"], no: JSON = ["decision": "decline"]
        switch method {
        case "item/commandExecution/requestApproval": break
        case "item/fileChange/requestApproval": break
        case "item/permissions/requestApproval":
            yes = ["permissions": p["permissions"] as? JSON ?? [:], "scope": "turn"]
            no = ["permissions": JSON(), "scope": "turn"]
        case "mcpServer/elicitation/request":
            yes = ["action": "accept", "content": JSON()]
            no = ["action": "decline"]
            if p["mode"] as? String == "url" || !((p["requestedSchema"] as? JSON)?["properties"] as? JSON ?? [:]).isEmpty {
                try writer.write(contentsOf: Self.line(["id": id, "result": no]))
                stream.yield(.activity(UUID().uuidString, "已拒绝暂不支持的 MCP 表单或登录请求", ""))
                return
            }
        default:
            try writer.write(contentsOf: Self.line(["id": id, "error": ["code": -32601, "message": "Unsupported: "+method]]))
            return
        }
        let accept = try Self.line(["id": id, "result": yes])
        let decline = try Self.line(["id": id, "result": no])
        let changes = patches[p["itemId"] as? String ?? ""] ?? []
        let info = try ApprovalInfo(method, p, directory: directory, changes: changes)
        stream.yield(.approval(Approval(info: info) { [writer, stream] allow in
            do { try writer.write(contentsOf: allow ? accept : decline) }
            catch {
                stream.yield(.failure("无法发送审批结果：" + error.localizedDescription))
                stream.finish()
            }
        }))
    }
}
