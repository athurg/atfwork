import Foundation

enum ApprovalDecision { case deny, once, turn, session }

struct Approval: Sendable, Equatable, Identifiable {
    let id = UUID()
    let info: ApprovalInfo
    let respond: @Sendable (Bool) -> Void
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

struct ApprovalInfo: Sendable {
    let title, detail, raw: String
    let key: Data?

    init(_ method: String, _ params: JSON, directory: String, changes: [JSON] = []) throws {
        let data = try JSONSerialization.data(withJSONObject: params, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        raw = String(decoding: data, as: UTF8.self)
        var fields = params
        // Only discard transport identifiers. Changes to arguments or permission details require a fresh decision.
        for name in ["turnId", "itemId", "startedAtMs", "approvalId"] { fields[name] = nil }
        var lines: [String] = []
        func add(_ label: String, _ value: Any?) {
            if let text = value as? String, !text.isEmpty { lines.append(label + "　" + text) }
        }
        add("原因", params["reason"])
        let message = params["message"] as? String ?? ""
        var reusable = false
        switch method {
        case "item/commandExecution/requestApproval":
            title = "请求执行命令"
            let command = params["command"] as? String ?? ""
            add("命令", command)
            add("工作目录", params["cwd"] as? String ?? directory)
            add("网络访问", (params["networkApprovalContext"] as? JSON)?["host"])
            reusable = !command.isEmpty && params["cwd"] is String
        case "item/fileChange/requestApproval":
            title = "请求修改文件"
            add("授权目录", params["grantRoot"])
            for change in changes {
                let kind = change["kind"] as? JSON
                let action = kind?["type"] as? String ?? ""
                add(["add": "新增", "update": "修改", "delete": "删除"][action] ?? "文件", change["path"])
                add("移动至", kind?["movePath"])
                add("变更", change["diff"])
            }
            reusable = !changes.isEmpty && changes.allSatisfy {
                !($0["path"] as? String ?? "").isEmpty && !($0["diff"] as? String ?? "").isEmpty
            }
        case "item/permissions/requestApproval":
            title = "请求授予本轮权限"
            let permissions = params["permissions"] as? JSON ?? [:]
            lines += Self.describe(permissions)
            reusable = !permissions.isEmpty
        default:
            var meta = params["_meta"] as? JSON ?? [:]
            let source = meta["connector_name"] as? String ?? params["serverName"] as? String
            if meta["connector_id"] as? String == "computer-use",
               meta["codex_approval_kind"] as? String == "mcp_tool_call",
               let match = message.wholeMatch(of: /Allow Computer Use to use "([^"\r\n]+)"\?/) {
                title = "请求操作应用程序"
                add("目标应用", String(match.1))
                add("请求来源", source ?? "Computer Use")
                lines.append("允许 Computer Use 访问并操作此应用。")
                meta["callId"] = nil
                fields["_meta"] = meta
                reusable = !(params["serverName"] as? String ?? "").isEmpty
            } else {
                title = "请求使用 MCP 工具"
                add("请求来源", source)
                add("工具", meta["tool_name"] ?? params["toolName"])
                add("请求内容", message)
            }
            if let args = (params["arguments"] ?? meta["arguments"]) as? JSON {
                lines += Self.describe(args)
            }
        }
        if !method.hasPrefix("mcp") { add("说明", message) }
        if let extra = params["additionalPermissions"] as? JSON { lines += Self.describe(extra) }
        detail = lines.isEmpty ? "请展开技术详情核对请求内容。" : lines.joined(separator: "\n")
        key = reusable ? try JSONSerialization.data(withJSONObject: [method, directory, fields, changes] as [Any], options: .sortedKeys) : nil
    }

    private static func describe(_ fields: JSON) -> [String] {
        let names = ["fileSystem": "文件系统", "network": "网络", "enabled": "启用",
                     "read": "读取", "write": "写入", "path": "路径", "access": "访问方式", "entries": "规则"]
        func rows(_ value: Any, _ label: String) -> [String] {
            if let object = value as? JSON {
                return object.keys.sorted().flatMap { key in
                    rows(object[key]!, [label, names[key] ?? key].filter { !$0.isEmpty }.joined(separator: " · "))
                }
            }
            if let array = value as? [Any] { return array.flatMap { rows($0, label) } }
            if value is NSNull { return [] }
            let text: String
            if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
                text = number.boolValue ? "是" : "否"
            } else {
                text = String(describing: value)
            }
            return [label + "　" + text]
        }
        return rows(fields, "")
    }
}
