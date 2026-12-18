import SwiftUI

struct Message: Identifiable, Codable {
    enum Kind: String, Codable { case user, assistant, activity, notice }
    var id = UUID()
    var kind: Kind
    var text: String
    var detail = ""
}

struct Chat: Identifiable, Codable {
    var id = UUID()
    let directory: String
    var thread: String?
    var options: Options?
    var draft = ""
    var messages: [Message] = []
    var folder: String { URL(fileURLWithPath: directory).lastPathComponent }
    var title: String {
        guard let first = messages.first(where: { $0.kind == .user }) else { return "新会话" }
        return String(first.text.prefix(48)).replacingOccurrences(of: "\n", with: " ")
    }
}

@MainActor @Observable
final class Store {
    var chats: [Chat] = []
    var selected: UUID?
    var running: [UUID: Task<Void, Never>] = [:]
    var approvals: [UUID: [Approval]] = [:]
    var models: [ModelOption] = []
    var modelError: String?

    func loadModels() async {
        modelError = nil
        for await event in Codex.run(directory: NSHomeDirectory(), thread: nil, prompt: nil, binary: binary) {
            switch event {
            case .models(let list):
                models = list
                if list.isEmpty { modelError = "没有可用模型" }
            case .failure(let error): modelError = error
            default: break
            }
        }
    }

    func decide(_ id: UUID, _ request: Approval, allow: Bool) {
        guard approvals[id]?.first == request else { return }
        approvals[id]?.removeFirst()
        request.respond(allow)
    }

    var issue: String?
    private let file: URL
    private var canWrite = true
    private var pendingSave: Task<Void, Never>?
    private let binary: String?

    init(file: URL = URL.applicationSupportDirectory.appending(path: "ATFWork/chats.json"),
         binary: String? = Codex.executable) {
        self.file = file
        self.binary = binary
        if FileManager.default.fileExists(atPath: file.path) {
            do { chats = try JSONDecoder().decode([Chat].self, from: Data(contentsOf: file)) }
            catch {
                canWrite = false
                issue = "无法读取 \(file.path)，已暂停保存以保护历史记录。\n\(error.localizedDescription)"
            }
        }
        selected = chats.first?.id
    }

    func save() {
        pendingSave?.cancel()
        guard canWrite else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(chats).write(to: file, options: .atomic)
        } catch { issue = "保存失败：\(error.localizedDescription)" }
    }

    func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task {
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { save() }
        }
    }

    func create(_ directory: String) {
        let chat = Chat(directory: directory)
        chats.insert(chat, at: 0)
        selected = chat.id
        save()
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "新建会话"
        panel.message = "选择 Codex 可以读取和修改的工作目录"
        if panel.runModal() == .OK, let folder = panel.url { create(folder.path) }
    }

    func stop(_ id: UUID) {
        guard let task = running.removeValue(forKey: id),
              let i = chats.firstIndex(where: { $0.id == id }) else { return }
        approvals[id] = nil
        task.cancel()
        chats[i].messages.append(Message(kind: .notice, text: "已停止。已执行的操作可能仍然生效。"))
        save()
    }

    func send(_ id: UUID) {
        guard running[id] == nil, let i = chats.firstIndex(where: { $0.id == id }) else { return }
        let options = chats[i].options ?? Options()
        let prompt = chats[i].draft
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let directory = chats[i].directory, thread = chats[i].thread
        chats[i].draft = ""
        chats[i].messages.append(Message(kind: .user, text: prompt))
        save()
        running[id] = Task {
            guard !Task.isCancelled else { return }
            var items: [String: Int] = [:]
            for await event in Codex.run(directory: directory, thread: thread, prompt: prompt, options: options, binary: binary) {
                guard !Task.isCancelled, let index = chats.firstIndex(where: { $0.id == id }) else { return }
                switch event {
                case .approval(let request): approvals[id, default: []].append(request)
                case .models: break
                case .thread(let key): chats[index].thread = key
                case .failure(let error):
                    chats[index].messages.append(Message(kind: .notice, text: error))
                    if chats[index].draft.isEmpty { chats[index].draft = prompt }
                case .complete: break
                case .activity, .reply:
                    let key: String
                    var message: Message
                    if case let .activity(k, text, detail) = event {
                        key = k
                        message = Message(kind: .activity, text: text, detail: detail)
                    } else if case let .reply(k, text) = event {
                        key = k
                        message = Message(kind: .assistant, text: text)
                    } else { continue }
                    if let position = items[key] {
                        message.id = chats[index].messages[position].id
                        chats[index].messages[position] = message
                    } else {
                        items[key] = chats[index].messages.count
                        chats[index].messages.append(message)
                    }
                    scheduleSave()
                    continue
                }
                save()
            }
            if !Task.isCancelled {
                approvals[id] = nil
                running[id] = nil
            }
        }
    }
}
