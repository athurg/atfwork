import Foundation

enum Event: Equatable, Sendable {
    case thread(String), reply(String, String), activity(String, String, String)
    case failure(String), complete

    static func parse(_ data: Data) -> Event? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        func message(_ value: Any?) -> String? {
            (value as? [String: Any])?["message"] as? String ?? value as? String
        }
        switch type {
        case "thread.started":
            return (object["thread_id"] as? String).map(Event.thread)
        case "turn.completed": return .complete
        case "turn.failed", "error":
            return .failure(message(object["error"]) ?? message(object["message"]) ?? "Codex 执行失败")
        case "item.started", "item.updated", "item.completed":
            guard let item = object["item"] as? [String: Any],
                  let id = item["id"] as? String else { return nil }
            let status = item["status"] as? String ?? ""
            switch item["type"] as? String {
            case "agent_message": return (item["text"] as? String).map { .reply(id, $0) }
            case "command_execution":
                let command = item["command"] as? String ?? "命令"
                let output = item["aggregated_output"] as? String ?? ""
                let code = (item["exit_code"] as? Int).map { " · 退出码 \($0)" } ?? ""
                return .activity(id, command, String(output.prefix(32000)) + code)
            case "file_change":
                let files = item["changes"] as? [[String: Any]] ?? []
                return .activity(id, "文件变更 · " + status,
                    files.map { "\($0["kind"] ?? "")  \($0["path"] ?? "")" }.joined(separator: "\n"))
            case "mcp_tool_call", "dynamic_tool_call":
                return .activity(id, item["tool"] as? String ?? "工具调用", status)
            case "web_search": return .activity(id, "搜索", item["query"] as? String ?? "")
            case "error": return .failure(message(item["message"]) ?? "工具出错")
            default: return nil
            }
        default: return nil
        }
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

    static func run(directory: String, thread: String?, prompt: String,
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
            process.environment = env
            var args = ["exec", "--json", "--skip-git-repo-check", "-s", "workspace-write", "-C", directory]
            if let thread { args += ["resume", thread] }
            process.arguments = args + ["-"]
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
            DispatchQueue.global().async {
                let writer = input.fileHandleForWriting
                defer { try? writer.close() }
                try? writer.write(contentsOf: Data(prompt.utf8))
            }
            let diagnostics = Task.detached {
                let data = errors.fileHandleForReading.readDataToEndOfFile()
                return String(decoding: data.suffix(4000), as: UTF8.self)
            }
            Task.detached {
                var buffer = Data()
                var completed = false, failure: String?
                func consume(_ data: Data) {
                    guard let event = Event.parse(data) else { return }
                    switch event {
                    case .complete: completed = true
                    case .failure(let detail): failure = detail
                    default: stream.yield(event)
                    }
                }
                while true {
                    let chunk = output.fileHandleForReading.availableData
                    if chunk.isEmpty { break }
                    buffer.append(chunk)
                    while let end = buffer.firstIndex(of: 10) {
                        consume(Data(buffer[..<end]))
                        buffer.removeSubrange(...end)
                    }
                }
                if !buffer.isEmpty { consume(buffer) }
                process.waitUntilExit()
                let log = await diagnostics.value
                if completed && process.terminationStatus == 0 {
                    stream.yield(.complete)
                } else {
                    stream.yield(.failure(failure ?? (log.isEmpty ? "Codex 意外结束（\(process.terminationStatus)）" : log)))
                }
                stream.finish()
            }
        }
    }
}
