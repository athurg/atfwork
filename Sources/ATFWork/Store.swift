import SwiftUI

struct Message: Identifiable, Codable {
    enum Kind: String, Codable { case user, assistant, activity, notice }
    var id = UUID()
    var kind: Kind
    var text: String
    var detail = ""
    var tool: ToolKind?
    var images: [Attachment]?
    var timestamp: Date? = Date()
    var elapsed: TimeInterval?
    var itemDuration: TimeInterval?
    var thinkingDuration: TimeInterval?
    var toolDuration: TimeInterval?

    // Hide the metadata line even when a streaming delta splits its opening marker.
    private static let marker = "<!--atf-next:"
    private var trailer: Substring? {
        let end = text.lastIndex(where: { !$0.isWhitespace }).map { text.index(after: $0) } ?? text.startIndex
        let body = text[..<end]
        guard let newline = body.lastIndex(where: { $0.isNewline }) else { return nil }
        let line = body[body.index(after: newline)...].drop(while: { $0.isWhitespace })
        return line.hasPrefix(Self.marker) || Self.marker.hasPrefix(line) ? line : nil
    }

    var replyText: String {
        guard elapsed == nil, let trailer else { return text }
        return String(text[..<trailer.startIndex]).trimmingCharacters(in: .newlines)
    }

    mutating func extractSuggestion() -> String? {
        guard kind == .assistant, let trailer, trailer.hasPrefix(Self.marker), trailer.hasSuffix("-->") else { return nil }
        let prompt = trailer.dropFirst(Self.marker.count).dropLast(3).trimmingCharacters(in: .whitespaces)
        let answer = String(text[..<trailer.startIndex]).trimmingCharacters(in: .newlines)
        guard !answer.isEmpty else { return nil }
        text = answer
        return !prompt.isEmpty && prompt.count <= 160 ? prompt : nil
    }

    var elapsedLabel: String? {
        guard let elapsed else { return nil }
        return "用时 " + Self.durationLabel(elapsed)
    }

    static func durationLabel(_ elapsed: TimeInterval) -> String {
        if elapsed < 1 { return "不到 1 秒" }
        let seconds = Int(elapsed.rounded())
        return [(seconds / 3600, "小时"), (seconds / 60 % 60, "分钟"), (seconds % 60, "秒")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " ")
    }
}

struct Chat: Identifiable, Codable {
    var id = UUID()
    var directory: String
    var worktreeSource: String?
    var project: String { worktreeSource ?? directory }
    var archived: Bool?
    var temporary: Bool?
    var updatedAt: Date?
    var lastInteractionAt: Date?
    var pinnedAt: Date?
    var sortDate: Date { lastInteractionAt ?? updatedAt ?? .distantPast }
    var isTemporary: Bool { temporary == true }
    var thread: String?
    var usage: SessionUsage?
    var options: Options?
    var suggestion: String?
    var draft = ""
    var draftImages: [Attachment]?
    var queued: [Message]?
    var messages: [Message] = [] {
        didSet { updatedAt = Date() }
    }
    mutating func finishTurn(at end: Date = Date(), progress: TurnProgress? = nil) {
        guard !messages.isEmpty, let start = progress?.started ?? messages.last(where: { $0.kind == .user })?.timestamp else { return }
        let last = messages.count - 1
        messages[last].thinkingDuration = progress?.thinking.duration(at: end)
        messages[last].toolDuration = progress?.calls.duration(at: end)
        messages[last].elapsed = max(0, end.timeIntervalSince(start))
    }

    var folder: String { URL(fileURLWithPath: directory).lastPathComponent }
    var manualTitle: String?
    var generatedTitle: String?

    var title: String {
        if let manualTitle { return manualTitle }
        if let generatedTitle { return generatedTitle }
        guard let first = messages.first(where: { $0.kind == .user }) else { return "新会话" }
        if first.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "图片" }
        return String(first.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48)).replacingOccurrences(of: "\n", with: " ")
    }
}

struct NewChatDraft {
    var directory: String?
    var useWorktree = false
    var options: Options?
    var text = ""
    var images: [Attachment]?
}

struct ChatFilter: Codable, Equatable {
    var includeArchived = false
    var days = 0

    func cutoff(at now: Date, calendar: Calendar = .current) -> Date? {
        guard days > 0 else { return nil }
        return calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: now))
    }
}

struct ChatFilters: Codable, Equatable {
    var temporary = ChatFilter()
    var projects = ChatFilter()
}

private struct Archive: Codable {
    var filters: ChatFilters?
    var filter: ChatFilter?
    var chats: [Chat]
    var projects: [String]

    func write(to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
    }
}

@MainActor @Observable
final class Store {
    var chats: [Chat] = []
    private(set) var projects: [String] = []
    var selected: UUID?
    var pending = NewChatDraft()

    private(set) var creatingWorktree = false

    func begin(in directory: String? = nil) {
        guard !creatingWorktree else { selected = nil; return }
        if let directory, !projects.contains(directory),
           chats.contains(where: { !$0.isTemporary && $0.project == directory }) {
            let restored = projects + [directory]
            guard persist(chats, projectList: restored) else { return }
            projects = restored
        }
        pending.useWorktree = false
        pending.directory = directory
        selected = nil
    }

    func sendFirstMessage() {
        let draft = pending
        guard !creatingWorktree, selected == nil, draft.images?.isEmpty == false || !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let options = draft.options ?? newChatOptions
        if let directory = draft.directory {
            guard Self.directoryAvailable(directory) else {
                issue = "无法访问目录，请重新选择。\n" + directory
                return
            }
            if draft.useWorktree {
                creatingWorktree = true
                let parent = file.deletingLastPathComponent().appending(path: "Worktrees")
                Task {
                    defer { creatingWorktree = false }
                    do {
                        let path = try await Task.detached(priority: .userInitiated) {
                            try Worktree.create(in: directory, under: parent)
                        }.value
                        let previous = selected
                        let ready = pending
                        create(directory, options: options, text: ready.text, worktree: path)
                        finishFirstMessage(ready)
                        if let previous { selected = previous }
                    } catch {
                        issue = "无法创建 Git 工作树，请确认目录属于已有提交的 Git 仓库。\n" + error.localizedDescription
                    }
                }
                return
            }
            create(directory, options: options, text: draft.text)
        } else {
            createTemporary(options: options, text: draft.text)
        }
        finishFirstMessage(draft)
    }

    private func finishFirstMessage(_ draft: NewChatDraft) {
        guard let selected, let index = chats.firstIndex(where: { $0.id == selected }) else { return }
        chats[index].draftImages = draft.images
        pending = NewChatDraft()
        send(selected, afterSavingDefaults: defaultsWrite)
    }

    var missingTemporary: UUID?

    private var savedFilters = ChatFilters()
    var filters: ChatFilters {
        get { savedFilters }
        set {
            guard newValue != savedFilters else { return }
            savedFilters = newValue
            reconcileSelection()
            save()
        }
    }

    private var today = Date()

    func refreshDay() {
        today = Date()
        reconcileSelection()
    }

    private var visibleChats: [Chat] {
        let temporaryCutoff = filters.temporary.cutoff(at: today)
        let projectCutoff = filters.projects.cutoff(at: today)
        let listed = Set(projects)
        return chats.filter { chat in
            if running[chat.id] != nil { return true }
            guard chat.isTemporary || listed.contains(chat.project) else { return false }
            let filter = chat.isTemporary ? filters.temporary : filters.projects
            if !filter.includeArchived && chat.archived == true { return false }
            if chat.pinnedAt != nil { return true }
            guard let cutoff = chat.isTemporary ? temporaryCutoff : projectCutoff else { return true }
            return (chat.updatedAt ?? .distantPast) >= cutoff
        }
    }

    private func reconcileSelection() {
        guard let selected else { return }
        let visible = visibleChats
        if !visible.contains(where: { $0.id == selected }) {
            self.selected = mostRecent(visible)
        }
    }

    private func mostRecent(_ list: [Chat]) -> UUID? {
        list.max { $0.sortDate < $1.sortDate }?.id
    }

    var groupedChats: [String?: [Chat]] {
        let recent = visibleChats.sorted { lhs, rhs in
            switch (lhs.pinnedAt, rhs.pinnedAt) {
            case let (left?, right?): return left > right
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return lhs.sortDate > rhs.sortDate
            }
        }
        return Dictionary(grouping: recent) { $0.isTemporary ? nil : $0.project }
    }

    private(set) var missingDirectories = Set<String>()

    nonisolated static func directoryAvailable(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    func monitorDirectories() async {
        while !Task.isCancelled {
            var paths = Set(projects)
            if let directory = pending.directory { paths.insert(directory) }
            if let chat = chats.first(where: { $0.id == selected }), !chat.isTemporary {
                paths.insert(chat.directory)
            }
            let missing = await Task.detached(priority: .utility) { [paths] in
                paths.filter { !Store.directoryAvailable($0) }
            }.value
            guard !Task.isCancelled else { return }
            if missing != missingDirectories { missingDirectories = missing }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    private func validateDirectory(_ chat: Chat) -> Bool {
        guard !chat.isTemporary else { return true }
        guard Self.directoryAvailable(chat.directory) else {
            missingDirectories.insert(chat.directory)
            issue = (chat.worktreeSource == nil ? "工作目录不可用，请恢复目录或重新定位项目。" : "工作树不可用，请恢复原目录。") + "\n" + chat.directory
            return false
        }
        return true
    }

    func projectBusy(_ path: String) -> Bool {
        (creatingWorktree && pending.directory == path) ||
            chats.contains { !$0.isTemporary && $0.project == path && running[$0.id] != nil }
    }

    func removeProject(_ path: String, deleteRecords: Bool) {
        guard projects.contains(path), !projectBusy(path) else { return }
        let remaining = projects.filter { $0 != path }
        let affected = chats.filter { !$0.isTemporary && $0.project == path }
        let updated = deleteRecords ? chats.filter { $0.isTemporary || $0.project != path } : chats
        guard persist(updated, projectList: remaining) else { return }
        projects = remaining
        chats = updated
        if pending.directory == path {
            pending.directory = nil
            pending.useWorktree = false
        }
        for chat in affected {
            if deleteRecords { cleanupDeletedChat(chat) }
            else { clearGrants(chat.id) }
        }
        reconcileSelection()
    }

    func relocateProject(_ path: String, to destination: String) {
        guard let index = projects.firstIndex(of: path), !projectBusy(path), path != destination else { return }
        guard Self.directoryAvailable(destination) else { issue = "无法访问所选目录。"; return }
        guard !projects.contains(destination),
              !chats.contains(where: { !$0.isTemporary && $0.project == destination }) else {
            issue = "该目录已有项目记录，请选择其他目录。"
            return
        }
        var moved = projects
        moved[index] = destination
        var updated = chats
        for i in updated.indices where !updated[i].isTemporary && updated[i].project == path {
            if updated[i].worktreeSource != nil { updated[i].worktreeSource = destination }
            else { updated[i].directory = destination }
        }
        guard persist(updated, projectList: moved) else { return }
        for chat in chats where !chat.isTemporary && chat.project == path { clearGrants(chat.id) }
        projects = moved
        chats = updated
        if pending.directory == path { pending.directory = destination }
    }

    func moveProjects(from offsets: IndexSet, to destination: Int) {
        projects.move(fromOffsets: offsets, toOffset: destination)
        save()
    }
    var progress: [UUID: TurnProgress] = [:]
    private var targets: [UUID: (TurnWriter, String, String)] = [:]
    private(set) var inserting: [UUID: UUID] = [:]
    private var paused = Set<UUID>()
    var running: [UUID: Task<Void, Never>] = [:]
    var approvals: [UUID: [Approval]] = [:]
    var quota: Quota?
    var refreshingQuota = false
    private var quotaRevision = 0

    func refreshQuota() async {
        guard !refreshingQuota else { return }
        refreshingQuota = true
        defer { refreshingQuota = false }
        let revision = quotaRevision
        var snapshot: Quota?
        for await event in Codex.run(home: codexHome, directory: NSHomeDirectory(), thread: nil, prompt: nil,
                                     quotaOnly: true, binary: binary) {
            if case .quota(let value) = event { snapshot = value }
        }
        // A conversation may already have received fresher data.
        if revision == quotaRevision && !Task.isCancelled { quota = snapshot }
    }

    var models: [ModelOption] = []
    var modelError: String?
    var configuredModel: String?
    var configuredEffort: String?
    private var configuredReviewer: String?
    private var configuredTier: String?

    func speedTier(for options: Options) -> String? {
        let model = models.first { $0.model == (options.model ?? defaultModelID) }
        let tier = options.serviceTier ?? configuredTier ?? model?.defaultServiceTier
        if tier == "priority" || tier == "fast" {
            return model?.supportsFast == false ? "default" : "priority"
        }
        return tier
    }

    var newChatOptions: Options {
        Options(serviceTier: speedTier(for: Options()) ?? "default", automatic: configuredReviewer != "user")
    }
    private var defaultsWrite: Task<Void, Never>?
    private var pendingDefaultEdits: [String: String?] = [:]
    private var defaultsRevision = 0
    var defaultModelID: String? { configuredModel ?? models.first(where: { $0.isDefault })?.model }
    var modelDirectory: String {
        if let selected, let chat = chats.first(where: { $0.id == selected }) {
            return chat.isTemporary || missingDirectories.contains(chat.directory) ? NSHomeDirectory() : chat.directory
        }
        guard let path = pending.directory, !missingDirectories.contains(path) else { return NSHomeDirectory() }
        return path
    }

    func loadModels() async {
        await defaultsWrite?.value
        guard !Task.isCancelled else { return }
        let directory = modelDirectory
        let revision = defaultsRevision
        modelError = nil
        configuredModel = nil
        configuredEffort = nil
        for await event in Codex.run(home: codexHome, directory: directory, thread: nil, prompt: nil, binary: binary) {
            guard !Task.isCancelled, directory == modelDirectory, revision == defaultsRevision else { return }
            switch event {
            case .models(let list, let model, let effort, let reviewer, let tier):
                configuredTier = tier
                configuredModel = model
                configuredEffort = effort
                configuredReviewer = reviewer
                models = list
                if list.isEmpty { modelError = "没有可用模型" }
                else if defaultModelID == nil { modelError = "Codex 未提供默认模型，请手动选择" }
            case .failure(let error): modelError = error
            default: break
            }
        }
    }

    func saveNewChatDefaults(_ edits: [String: String?]) {
        defaultsRevision += 1
        pendingDefaultEdits.merge(edits) { _, latest in latest }
        guard defaultsWrite == nil else { return }
        defaultsWrite = Task {
            while !pendingDefaultEdits.isEmpty {
                let edits = pendingDefaultEdits
                pendingDefaultEdits.removeAll()
                var error = "Codex 未确认配置已写入。"
                for await event in Codex.run(home: codexHome, directory: NSHomeDirectory(), thread: nil,
                                             prompt: nil, configEdits: edits, binary: binary) {
                    switch event {
                    case .complete: error = ""
                    case .failure(let message): error = message
                    default: break
                    }
                }
                if !error.isEmpty { issue = "无法保存新会话默认设置。\n" + error }
            }
            defaultsWrite = nil
            Task { await loadModels() }
        }
    }

    private var turnGrants: [UUID: Set<Data>] = [:]
    private var sessionGrants: [UUID: Set<Data>] = [:]

    func hasGrants(_ id: UUID) -> Bool {
        turnGrants[id] != nil || sessionGrants[id] != nil
    }

    func clearGrants(_ id: UUID) {
        turnGrants[id] = nil
        sessionGrants[id] = nil
    }

    func enqueue(_ id: UUID, _ request: Approval) {
        if let key = request.info.key,
           turnGrants[id]?.contains(key) == true || sessionGrants[id]?.contains(key) == true {
            request.respond(true)
        } else {
            approvals[id, default: []].append(request)
        }
    }

    func decide(_ id: UUID, _ request: Approval, _ decision: ApprovalDecision) {
        guard approvals[id]?.first == request else { return }
        approvals[id]?.removeFirst()
        request.respond(decision != .deny)
        guard let key = request.info.key else { return }
        switch decision {
        case .turn: turnGrants[id, default: []].insert(key)
        case .session: sessionGrants[id, default: []].insert(key)
        default: return
        }
        approvals[id]?.removeAll { pending in
            guard pending.info.key == key else { return false }
            pending.respond(true)
            return true
        }
    }

    var issue: String?
    private let file: URL
    private var codexHome: URL { file.deletingLastPathComponent().appending(path: "Codex") }
    private var canWrite = true
    // Submit snapshots in main-actor order, including synchronous saves on exit.
    private let writer = DispatchQueue(label: "ATFWork.archive", qos: .utility)
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    private let binary: String?

    init(file: URL = Edition.directory.appending(path: "chats.json"),
         binary: String? = Codex.executable) {
        self.file = file
        self.binary = binary
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                let data = try Data(contentsOf: file)
                let decoder = JSONDecoder()
                if let archive = try? decoder.decode(Archive.self, from: data) {
                    chats = archive.chats
                    projects = archive.projects
                    let previous = archive.filter ?? ChatFilter()
                    savedFilters = archive.filters ?? ChatFilters(temporary: previous, projects: previous)
                } else {
                    chats = try decoder.decode([Chat].self, from: data)
                    for chat in chats where !projects.contains(chat.project) {
                        projects.append(chat.project)
                    }
                }
            }
            catch {
                canWrite = false
                issue = "无法读取 \(file.path)，已暂停保存以保护历史记录。\n\(error.localizedDescription)"
            }
        }
        // Freeze legacy ordering before any background message changes updatedAt.
        for i in chats.indices where chats[i].lastInteractionAt == nil {
            chats[i].lastInteractionAt = chats[i].sortDate
        }
        selected = mostRecent(visibleChats)
    }

    func renameChat(_ id: UUID, to value: String) {
        let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let i = chats.firstIndex(where: { $0.id == id }) else { return }
        var updated = chats
        updated[i].manualTitle = title
        if persist(updated) { chats = updated }
    }

    func applyGeneratedTitle(_ title: String, to id: UUID) {
        guard let i = chats.firstIndex(where: { $0.id == id }),
              chats[i].manualTitle == nil, chats[i].generatedTitle == nil else { return }
        var updated = chats
        updated[i].generatedTitle = title
        if persist(updated) { chats = updated }
    }

    private func generateTitle(for chat: Chat, question: String) {
        guard chat.manualTitle == nil, chat.generatedTitle == nil, let binary,
              let answer = chat.messages.last(where: { $0.kind == .assistant })?.replyText,
              !answer.isEmpty else { return }
        let home = codexHome, id = chat.id
        Task { [weak self] in
            let title = await Task.detached(priority: .utility) {
                try? Codex.chatTitle(question: question, answer: answer, home: home, binary: binary)
            }.value
            if let title { self?.applyGeneratedTitle(title, to: id) }
        }
    }

    func setPinned(_ pinned: Bool, for id: UUID) {
        guard let i = chats.firstIndex(where: { $0.id == id }),
              chats[i].archived != true, (chats[i].pinnedAt != nil) != pinned else { return }
        var updated = chats
        updated[i].pinnedAt = pinned ? Date() : nil
        guard persist(updated) else { return }
        chats = updated
        reconcileSelection()
    }

    func setArchived(_ archived: Bool, for id: UUID) {
        guard running[id] == nil, let i = chats.firstIndex(where: { $0.id == id }) else { return }
        var updated = chats
        updated[i].archived = archived
        if archived { updated[i].pinnedAt = nil }
        guard persist(updated) else { return }
        chats = updated
        reconcileSelection()
    }

    func deleteChat(_ id: UUID) {
        guard running[id] == nil, let i = chats.firstIndex(where: { $0.id == id }) else { return }
        var updated = chats
        let removed = updated.remove(at: i)
        guard persist(updated) else { return }
        chats = updated
        cleanupDeletedChat(removed)
        reconcileSelection()
    }

    private func cleanupDeletedChat(_ removed: Chat) {
        let id = removed.id
        paused.remove(id)
        clearGrants(id)
        approvals[id] = nil
        if missingTemporary == id { missingTemporary = nil }
        for image in (removed.draftImages ?? []) + (removed.messages + (removed.queued ?? [])).flatMap({ $0.images ?? [] }) {
            discardIfUnused(image)
        }
    }

    func prepareForUpdate() -> Bool {
        guard !creatingWorktree, pending.text.isEmpty, pending.images?.isEmpty != false else { return false }
        guard persist(chats) else { return false }
        for id in Array(running.keys) { stop(id) }
        return persist(chats)
    }

    func save() { _ = persist(chats) }

    private func persist(_ snapshot: [Chat], projectList: [String]? = nil) -> Bool {
        guard canWrite else { return false }
        do {
            let archive = Archive(filters: filters, chats: snapshot, projects: projectList ?? projects)
            try writer.sync { try archive.write(to: file) }
            pendingSave?.cancel()
            return true
        } catch {
            issue = "保存失败：\(error.localizedDescription)"
            return false
        }
    }

    func discardIfUnused(_ image: Attachment) {
        guard !chats.contains(where: { chat in
            chat.draftImages?.contains(image) == true ||
            chat.queued?.contains { $0.images?.contains(image) == true } == true ||
            chat.messages.contains { $0.images?.contains(image) == true }
        }), pending.images?.contains(image) != true else { return }
        try? FileManager.default.removeItem(at: image.url)
    }

    func discardPendingImages() {
        let images = pending.images ?? []
        pending.images = nil
        for image in images { discardIfUnused(image) }
    }

    func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, canWrite else { return }
            let archive = Archive(filters: filters, chats: chats, projects: projects)
            do {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    writer.async { [file] in
                        continuation.resume(with: Result { try archive.write(to: file) })
                    }
                }
            } catch {
                if !Task.isCancelled { issue = "保存失败：\(error.localizedDescription)" }
            }
        }
    }

    func create(_ directory: String, options: Options? = nil, text: String = "", worktree: String? = nil) {
        let path = URL(fileURLWithPath: directory).standardizedFileURL.path
        if !projects.contains(path) { projects.append(path) }
        insert(Chat(directory: worktree ?? path, worktreeSource: worktree == nil ? nil : path, updatedAt: Date(), options: options, draft: text))
    }

    private func temporaryPath() throws -> String {
        let fm = FileManager.default
        let root = file.deletingLastPathComponent().appending(path: "Workspaces")
        try fm.createDirectory(at: root, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let url = root.appending(path: UUID().uuidString)
        try fm.createDirectory(at: url, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        return url.path
    }

    func createTemporary(options: Options? = nil, text: String = "") {
        do { insert(Chat(directory: try temporaryPath(), temporary: true, updatedAt: Date(), options: options, draft: text)) }
        catch { issue = "无法创建工作目录：\(error.localizedDescription)" }
    }

    func checkDirectory(_ id: UUID?) {
        guard let chat = chats.first(where: { $0.id == id }), chat.isTemporary,
              running[chat.id] == nil else { return }
        var folder: ObjCBool = false
        if !FileManager.default.fileExists(atPath: chat.directory, isDirectory: &folder) || !folder.boolValue {
            missingTemporary = chat.id
        }
    }

    func restoreTemporary(_ id: UUID) {
        guard let i = chats.firstIndex(where: { $0.id == id && $0.isTemporary }),
              running[id] == nil else { return }
        do {
            chats[i].directory = try temporaryPath()
            chats[i].messages.append(Message(kind: .notice, text: "已切换到新的空工作目录。"))
            missingTemporary = nil
            save()
        } catch { issue = "无法创建工作目录：\(error.localizedDescription)" }
    }

    private func insert(_ chat: Chat) {
        var chat = chat
        chat.lastInteractionAt = chat.updatedAt
        chats.insert(chat, at: 0)
        selected = chat.id
        save()
    }

    func chooseProjectLocation(_ path: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "重新定位"
        panel.message = "请选择此项目的新位置。普通会话将使用新目录，工作树会话保留原工作目录。不会移动文件。\n" + path
        if panel.runModal() == .OK, let folder = panel.url {
            relocateProject(path, to: folder.standardizedFileURL.path)
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选择目录"
        panel.message = "选择 Codex 可以读取和修改的工作目录"
        if panel.runModal() == .OK, let folder = panel.url { begin(in: folder.standardizedFileURL.path) }
    }

    func stop(_ id: UUID) {
        guard let task = running.removeValue(forKey: id),
              let i = chats.firstIndex(where: { $0.id == id }) else { return }
        approvals[id] = nil
        turnGrants[id] = nil
        let stopped = progress.removeValue(forKey: id)
        targets[id] = nil
        inserting[id] = nil
        task.cancel()
        chats[i].messages.append(Message(kind: .notice, text: "已停止。已执行的操作可能仍然生效。"))
        chats[i].finishTurn(progress: stopped)
        reconcileSelection()
        save()
    }

    func canInsert(_ id: UUID) -> Bool {
        targets[id] != nil && inserting[id] == nil
    }

    func insertQueued(_ id: UUID, _ messageID: UUID) {
        guard let i = chats.firstIndex(where: { $0.id == id }),
              let message = chats[i].queued?.first(where: { $0.id == messageID }),
              validateDirectory(chats[i]), startInsertion(id, message) else { return }
        chats[i].lastInteractionAt = Date()
        save()
    }

    private func startInsertion(_ id: UUID, _ message: Message) -> Bool {
        guard canInsert(id), let (writer, thread, turn) = targets[id] else { return false }
        do { try writer.insert(thread: thread, turn: turn, message: message) }
        catch { issue = "插入失败：" + error.localizedDescription; return false }
        inserting[id] = message.id
        return true
    }

    func removeQueued(_ id: UUID, _ message: Message) {
        guard inserting[id] != message.id, let i = chats.firstIndex(where: { $0.id == id }) else { return }
        chats[i].queued?.removeAll { $0.id == message.id }
        for image in message.images ?? [] { discardIfUnused(image) }
        save()
    }

    func resumeQueue(_ id: UUID) {
        send(id, fromQueue: true)
    }

    func send(_ id: UUID, afterSavingDefaults: Task<Void, Never>? = nil,
              insert: Bool = false, fromQueue: Bool = false) {
        guard let i = chats.firstIndex(where: { $0.id == id }) else { return }
        guard validateDirectory(chats[i]) else { return }
        let preferences = chats[i].options ?? Options()
        let options = Options(model: preferences.model, effort: preferences.effort,
                              serviceTier: speedTier(for: preferences), automatic: preferences.automatic)
        let prompt: String
        let images: [Attachment]
        if fromQueue {
            guard running[id] == nil, let first = chats[i].queued?.first else { return }
            prompt = first.text
            images = first.images ?? []
        } else {
            prompt = chats[i].draft
            images = chats[i].draftImages ?? []
        }
        guard !images.isEmpty || !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let message = Message(kind: .user, text: prompt, images: images)
        if insert && !startInsertion(id, message) { return }
        if running[id] != nil {
            var queue = chats[i].queued ?? []
            if insert { queue.insert(message, at: 0) } else { queue.append(message) }
            chats[i].lastInteractionAt = message.timestamp
            chats[i].queued = queue
            chats[i].draft = ""
            chats[i].draftImages = nil
            save()
            return
        }
        checkDirectory(id)
        guard missingTemporary != id else { return }
        let directory = chats[i].directory, thread = chats[i].thread
        chats[i].suggestion = nil
        paused.remove(id)
        if fromQueue {
            chats[i].queued?.removeFirst()
        } else {
            chats[i].lastInteractionAt = message.timestamp
            if chats[i].queued?.isEmpty == false { paused.insert(id) }
            chats[i].draft = ""
            chats[i].draftImages = nil
        }
        let firstTurn = !chats[i].messages.contains { $0.kind == .user }
        chats[i].messages.append(message)
        save()
        progress[id] = TurnProgress(baseline: chats[i].usage?.total)
        running[id] = Task {
            await afterSavingDefaults?.value
            guard !Task.isCancelled else { return }
            var completed = false
            var items: [String: Int] = [:]
            for await event in Codex.run(home: codexHome, directory: directory, thread: thread, prompt: prompt,
                                         images: images, options: options, binary: binary) {
                guard !Task.isCancelled, let index = chats.firstIndex(where: { $0.id == id }) else { return }
                switch event {
                case let .ready(writer, thread, turn):
                    targets[id] = (writer, thread, turn)
                    continue
                case .inserted(let error):
                    guard let pending = inserting.removeValue(forKey: id),
                          let position = chats[index].queued?.firstIndex(where: { $0.id == pending }) else { continue }
                    if let error {
                        paused.insert(id)
                        chats[index].messages.append(Message(kind: .notice, text: "插入失败，消息已保留，队列已暂停。" + error))
                    } else if var message = chats[index].queued?.remove(at: position) {
                        message.timestamp = Date()
                        chats[index].messages.append(message)
                    }
                case .approval(let request): enqueue(id, request)
                case let .phase(key, label, tool, reasoning):
                    progress[id]?.change(key, label: label, tool: tool, reasoning: reasoning)
                    continue
                case let .delta(key, text):
                    if let position = items[key] {
                        chats[index].messages[position].text.append(text)
                    } else {
                        progress[id]?.change(key, label: "正在生成回复…", tool: false)
                        items[key] = chats[index].messages.count
                        let message = Message(kind: .assistant, text: text, timestamp: progress[id]?.starts[key] ?? Date())
                        progress[id]?.streamingReplies.insert(message.id)
                        chats[index].messages.append(message)
                    }
                    continue
                case .usage(let report, let model, let replay):
                    progress[id]?.update(report, replay: replay)
                    let previous = chats[index].usage
                    chats[index].usage = SessionUsage.update(previous, report: report, model: model)
                    scheduleSave()
                    continue
                case .quota(let update):
                    if let update {
                        quotaRevision += 1
                        quota = update
                    }
                    continue
                case .models: break
                case .thread(let key):
                    if chats[index].thread != key { clearGrants(id) }
                    chats[index].thread = key
                case .failure(let error):
                    chats[index].messages.append(Message(kind: .notice, text: error))
                    chats[index].finishTurn(progress: progress[id])
                    if chats[index].draft.isEmpty && chats[index].draftImages?.isEmpty != false {
                        chats[index].draft = prompt
                        chats[index].draftImages = images
                    }
                case .complete:
                    completed = true
                    if let last = chats[index].messages.indices.last, items.values.contains(last) {
                        let suggestion = chats[index].messages[last].extractSuggestion()
                        chats[index].suggestion = suggestion
                    }
                    chats[index].finishTurn(progress: progress[id])
                    if firstTurn { generateTitle(for: chats[index], question: prompt) }
                case .activity, .reply:
                    let key: String
                    var message: Message
                    if case let .activity(k, text, detail, tool) = event {
                        key = k
                        message = Message(kind: .activity, text: text, detail: detail, tool: tool)
                    } else if case let .reply(k, text) = event {
                        key = k
                        message = Message(kind: .assistant, text: text)
                    } else { continue }
                    if let start = progress[id]?.starts[key] {
                        message.timestamp = start
                        if let end = progress[id]?.ends[key] {
                            message.itemDuration = max(0, end.timeIntervalSince(start))
                        }
                    }
                    if let position = items[key] {
                        message.id = chats[index].messages[position].id
                        message.timestamp = chats[index].messages[position].timestamp
                        chats[index].messages[position] = message
                        if message.kind == .assistant {
                            progress[id]?.streamingReplies.remove(message.id)
                        }
                    } else {
                        items[key] = chats[index].messages.count
                        chats[index].messages.append(message)
                    }
                    if message.kind == .activity, progress[id]?.starts[key] != nil {
                        if message.itemDuration == nil {
                            progress[id]?.liveActivities.insert(message.id)
                        } else {
                            progress[id]?.liveActivities.remove(message.id)
                        }
                    }
                    scheduleSave()
                    continue
                }
                save()
            }
            if !Task.isCancelled {
                approvals[id] = nil
                turnGrants[id] = nil
                progress[id] = nil
                targets[id] = nil
                running[id] = nil
                if inserting.removeValue(forKey: id) != nil, let index = chats.firstIndex(where: { $0.id == id }) {
                    chats[index].messages.append(Message(kind: .notice, text: "未收到插入确认，队列已暂停。请核对后再发送。"))
                    save()
                } else if completed && !paused.contains(id) {
                    resumeQueue(id)
                }
                reconcileSelection()
            }
        }
    }
}
