import SwiftUI

@main
struct ATFWorkApp: App {
    private let instanceLock = InstanceLock.acquire()
    @State private var store = Store()
    var body: some Scene {
        Window(Edition.name, id: "main") {
            Workspace(store: store)
                .task { await store.loadModels() }
                .task { await store.refreshQuota() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    for id in Array(store.running.keys) { store.stop(id) }
                    store.save()
                    store.discardPendingImages()
                }
        }
        .defaultSize(width: 1060, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建会话") { store.begin() }.keyboardShortcut("n")
                Button("选择其他目录…", action: store.chooseFolder).keyboardShortcut("n", modifiers: [.command, .shift])
            }
        }
    }
}

struct Mark: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(LinearGradient(colors: Edition.current == Edition.developmentID ? [.orange, .red] : [Color(red: 0.22, green: 0.48, blue: 1), .indigo],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: 62, height: 62)
            .overlay(Image(systemName: "chevron.right.2").font(.system(size: 29, weight: .bold)).foregroundStyle(.white))
            .shadow(color: .indigo.opacity(0.22), radius: 12, y: 5)
    }
}

struct Sidebar: View {
    @Bindable var store: Store
    @State private var collapsed: Set<String> = []

    var body: some View {
        let groups = store.groupedChats
        List(selection: $store.selected) {
            Button("新建会话", systemImage: "square.and.pencil") { store.begin() }
                .help("新建会话 (⌘N)")
            Section {
                rows(groups[nil] ?? [])
            } header: {
                HStack {
                    Text("临时会话")
                    Spacer()
                    Button("新建临时会话", systemImage: "plus") { store.begin() }
                        .labelStyle(.iconOnly).help("新建临时会话")
                }
            }
            Section("项目会话") {
                ForEach(store.projects, id: \.self) { path in
                    DisclosureGroup(isExpanded: Binding(
                        get: { !collapsed.contains(path) },
                        set: { if $0 { collapsed.remove(path) } else { collapsed.insert(path) } }
                    )) {
                        rows(groups[path] ?? [])
                    } label: {
                        projectLabel(path)
                    }
                }
                .onMove { store.moveProjects(from: $0, to: $1) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Divider()
                HStack {
                    Text("订阅剩余额度")
                    Spacer()
                    Button {
                        Task { await store.refreshQuota() }
                    } label: {
                        Label("刷新额度", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                    }
                    .help("刷新额度")
                    .disabled(store.refreshingQuota)
                }
                .foregroundStyle(.secondary)
                if let quota = store.quota {
                    if let window = quota.primary { quotaRow(window, "主额度") }
                    if let window = quota.secondary { quotaRow(window, "次额度") }
                } else {
                    Text(store.refreshingQuota ? "正在查询…" : "暂时无法获取额度")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
            .background(.bar)
        }
        .buttonStyle(.borderless)
        .onChange(of: store.selected) {
            if let chat = store.chats.first(where: { $0.id == store.selected }) {
                collapsed.remove(chat.directory)
            }
        }
    }

    private func quotaRow(_ window: Quota.Window, _ fallback: String) -> some View {
        HStack {
            Text(window.label(fallback))
            ProgressView(value: Double(window.remaining), total: 100)
                .progressViewStyle(.linear)
                .controlSize(.small)
            Text("\(window.remaining)%").monospacedDigit()
        }
        .help(window.resetsAt.map {
            "重置时间 " + Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .shortened)
        } ?? "账号剩余额度")
    }

    private func projectLabel(_ path: String) -> some View {
        let url = URL(fileURLWithPath: path)
        let duplicate = store.projects.contains { $0 != path && URL(fileURLWithPath: $0).lastPathComponent == url.lastPathComponent }
        return HStack {
            Label(duplicate ? path : url.lastPathComponent, systemImage: "folder")
                .lineLimit(1).truncationMode(.middle).help(path)
            Spacer()
            Button("新建会话", systemImage: "plus") { store.begin(in: path) }
                .labelStyle(.iconOnly).help("在此项目中新建会话")
        }
        .contextMenu {
            Button("在此项目中新建会话") { store.begin(in: path) }
            if let i = store.projects.firstIndex(of: path) {
                Button("上移项目") { store.moveProjects(from: IndexSet(integer: i), to: i - 1) }
                    .disabled(i == 0)
                Button("下移项目") { store.moveProjects(from: IndexSet(integer: i), to: i + 2) }
                    .disabled(i == store.projects.count - 1)
            }
        }
    }

    private func rows(_ chats: [Chat]) -> some View {
        ForEach(chats) { chat in
            HStack {
                Text(chat.title).lineLimit(1)
                Spacer()
                if store.approvals[chat.id]?.first != nil {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                } else if store.running[chat.id] != nil {
                    ProgressView().controlSize(.mini)
                }
            }
            .padding(.vertical, 4).tag(chat.id).help(chat.title)
        }
    }
}

struct Workspace: View {
    @Bindable var store: Store
    var body: some View {
        NavigationSplitView {
            Sidebar(store: store)
                .navigationSplitViewColumnWidth(min: 195, ideal: 245, max: 360)
        } detail: {
            if let i = store.chats.firstIndex(where: { $0.id == store.selected }) {
                Conversation(chat: $store.chats[i], store: store).id(store.chats[i].id)
            } else {
                NewConversation(store: store)
            }
        }
        .frame(minWidth: 730, minHeight: 490)
        .onChange(of: store.selected, initial: true) { store.checkDirectory(store.selected) }
        .alert("临时目录已不可用", isPresented: Binding(
            get: { store.missingTemporary != nil },
            set: { if !$0 { store.missingTemporary = nil } }
        ), presenting: store.missingTemporary) { id in
            Button("创建新临时目录") { store.restoreTemporary(id) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("聊天记录会保留。新目录为空，原来的文件不会恢复。")
        }
        .alert(Edition.name, isPresented: Binding(get: { store.issue != nil }, set: { if !$0 { store.issue = nil } })) {
            Button("确定") { store.issue = nil }
        } message: { Text(store.issue ?? "") }
    }
}

struct NewConversation: View {
    @Bindable var store: Store

    var body: some View {
        VStack(spacing: 0) {
            Mark().padding(.bottom, 18)
            Text("今天想做什么？").font(.system(size: 26, weight: .semibold))
            Menu {
                Button("临时会话", systemImage: "clock") { store.begin() }
                if !store.projects.isEmpty {
                    Divider()
                    ForEach(store.projects, id: \.self) { path in
                        Button {
                            store.begin(in: path)
                        } label: {
                            Label((path as NSString).abbreviatingWithTildeInPath,
                                  systemImage: store.pending.directory == path ? "checkmark" : "folder")
                        }
                    }
                }
                Divider()
                Button("其他目录…", systemImage: "folder.badge.plus", action: store.chooseFolder)
            } label: {
                Label(store.pending.directory.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "选择项目或目录",
                      systemImage: "folder")
                    .lineLimit(1).truncationMode(.middle)
            }
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 260)
            .padding(.top, 20)
            Text(store.pending.directory ?? "未选择目录，发送后将创建临时会话。")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                .help(store.pending.directory ?? "临时文件可能被系统清理，请及时另存重要内容。")
                .padding(.horizontal, 24).padding(.vertical, 10)
            SessionControls(settings: $store.pending.options, store: store)
            MessageInput(store: store, directory: store.pending.directory, text: $store.pending.text, images: $store.pending.images, busy: false, action: store.sendFirstMessage)
                .id(store.pending.directory)
        }
        .frame(maxWidth: 720).frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("新建会话")
        .navigationSubtitle(Edition.name)
    }
}

struct MessageInput: View {
    let store: Store
    let directory: String?
    @Binding var text: String
    @Binding var images: [Attachment]?
    let busy: Bool
    let action: () -> Void
    @State private var preview = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Thumbnails(images: images ?? []) { image in
                    images?.removeAll { $0.id == image.id }
                    store.discardIfUnused(image)
                }
                HStack(alignment: .bottom, spacing: 12) {
                    if preview {
                        ScrollView {
                            MarkdownView(text, directory: directory).frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(height: 160).textSelection(.enabled)
                    } else {
                        Composer(text: $text, images: $images, error: $error) {
                            if !busy { action() }
                        }
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text("给 Codex 发送消息").foregroundStyle(.tertiary)
                                    .padding(.top, 7).padding(.leading, 5).allowsHitTesting(false)
                            }
                        }
                    }
                    Button { preview.toggle() } label: {
                        Image(systemName: preview ? "pencil" : "eye").frame(width: 28, height: 32)
                    }.buttonStyle(.plain).help(preview ? "编辑 Markdown" : "预览 Markdown")
                        .disabled(text.isEmpty && !preview)
                    Button {
                        preview = false
                        action()
                    } label: {
                        Image(systemName: busy ? "stop.circle.fill" : "arrow.up.circle.fill")
                            .font(.system(size: 31)).foregroundStyle(.tint)
                    }
                    .buttonStyle(.plain)
                    .disabled(!busy && images?.isEmpty != false && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help(busy ? "停止" : "发送")
                }
            }
            .font(.system(size: 15))
            .padding(14)
            .background(.background, in: RoundedRectangle(cornerRadius: 19))
            .overlay(RoundedRectangle(cornerRadius: 19).stroke(.quaternary))
            .shadow(color: .black.opacity(0.06), radius: 7, y: 2)
            .frame(maxWidth: 800).padding(.horizontal, 24)
            Text("Return 发送  ·  Shift Return 换行").font(.caption).foregroundStyle(.secondary).padding(.vertical, 10)
        }
        .alert("图片导入失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") { error = nil }
        } message: { Text(error ?? "") }
    }
}

struct Conversation: View {
    @Binding var chat: Chat
    let store: Store
    var busy: Bool { store.running[chat.id] != nil }
    var body: some View {
        VStack(spacing: 0) {
            if chat.messages.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: chat.isTemporary ? "clock" : "folder").font(.system(size: 36)).foregroundStyle(.tint)
                    Text(chat.isTemporary ? "临时会话" : chat.folder).font(.title.bold())
                    if chat.isTemporary {
                        Text("聊天记录会保留。系统可能清理临时文件，请及时另存重要内容。")
                            .foregroundStyle(.secondary)
                    } else {
                        Text(chat.directory).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Text("Codex 可以在此目录中读取和修改文件。").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 20) {
                            ForEach(TranscriptBlock.group(chat.messages)) { block in
                                if block.first.kind == .activity {
                                    ToolGroup(block: block, active: busy && block.items.last?.id == chat.messages.last?.id)
                                } else {
                                    MessageRow(message: block.first, directory: chat.directory)
                                }
                            }
                            if busy {
                                HStack {
                                    ProgressView().controlSize(.small)
                                    Text(store.approvals[chat.id]?.first == nil ? "Codex 正在处理…" : "等待批准…").foregroundStyle(.secondary)
                                }
                            }
                            Color.clear.frame(height: 1).id("bottom")
                        }
                        .frame(maxWidth: 800).padding(26).frame(maxWidth: .infinity)
                    }
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: chat.messages.count) { reader.scrollTo("bottom", anchor: .bottom) }
                    .onChange(of: busy) { reader.scrollTo("bottom", anchor: .bottom) }
                }
            }
            if let request = store.approvals[chat.id]?.first {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(request.title, systemImage: "hand.raised").bold()
                        Spacer()
                        Button("拒绝") { store.decide(chat.id, request, allow: false) }
                        Button("批准") { store.decide(chat.id, request, allow: true) }
                            .buttonStyle(.borderedProminent)
                    }
                    ScrollView {
                        Text(verbatim: request.detail).font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: 112)
                }.padding(12).background(.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                    .frame(maxWidth: 800).padding(.horizontal, 24)
            }
            SessionControls(settings: $chat.options, store: store)
                .disabled(busy).onChange(of: chat.options) { store.save() }
            MessageInput(store: store, directory: chat.directory, text: $chat.draft, images: $chat.draftImages, busy: busy) {
                if busy { store.stop(chat.id) } else { store.send(chat.id) }
            }
            .onChange(of: chat.draftImages) { store.scheduleSave() }
            .onChange(of: chat.draft) { store.scheduleSave() }
        }
        .navigationTitle(chat.isTemporary ? "临时会话" : chat.folder)
        .navigationSubtitle([Edition.current == Edition.developmentID ? "DEV" : nil,
                             chat.isTemporary ? nil : chat.directory].compactMap { $0 }.joined(separator: " · "))
        .toolbar {
            Button("在访达中打开", systemImage: "folder") {
                NSWorkspace.shared.open(URL(fileURLWithPath: chat.directory))
            }
        }
    }
}

struct MessageRow: View {
    let message: Message
    let directory: String
    @State private var hovering = false
    var body: some View {
        Group {
            switch message.kind {
            case .user:
                VStack(alignment: .leading, spacing: 7) {
                    Thumbnails(images: message.images ?? [])
                    if !message.text.isEmpty { MarkdownView(message.text, directory: directory) }
                }.fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 15).padding(.vertical, 11)
                    .background(Color.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 21))
                    .frame(maxWidth: 560, alignment: .trailing).padding(.leading, 44)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            case .assistant:
                MarkdownView(message.text, directory: directory)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.trailing, 22)
                    .overlay(alignment: .topTrailing) {
                        CopyButton(text: message.text).opacity(hovering ? 1 : 0)
                    }
                    .onHover { hovering = $0 }
                    .contextMenu { Button("复制回复") { copyText(message.text) } }
            case .activity:
                EmptyView()
            case .notice:
                Label(message.text, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            }
        }.textSelection(.enabled).font(.system(size: 15))
    }
}

private func copyText(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

struct CopyButton: View {
    let text: String
    @State private var copied = false
    var body: some View {
        Button {
            copyText(text)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1))
                copied = false
            }
        } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
        .buttonStyle(.borderless).help("复制")
    }
}

struct SessionControls: View {
    @Binding var settings: Options?
    let store: Store
    var options: Options { settings ?? Options() }
    var model: ModelOption? {
        store.models.first { $0.model == options.model } ??
            (options.model == nil ? store.models.first(where: { $0.isDefault }) : nil)
    }
    func update(_ change: (inout Options) -> Void) {
        var value = options
        change(&value)
        settings = value
    }
    func level(_ key: String?) -> String {
        guard let key else { return "默认深度" }
        return ["none":"关闭","minimal":"最低","low":"低","medium":"中","high":"高","xhigh":"极高"][key] ?? key
    }
    var body: some View {
        HStack(spacing: 12) {
            Menu {
                Button("跟随 Codex 配置") { update { $0.model = nil; $0.effort = nil } }
                ForEach(store.models) { entry in
                    Button(entry.displayName) {
                        update { $0.model = entry.model; $0.effort = entry.defaultReasoningEffort }
                    }
                }
                Divider()
                Button("刷新模型列表") { Task { await store.loadModels() } }
            } label: {
                Label(options.model.flatMap { model?.displayName ?? $0 } ?? "默认模型", systemImage: "cpu")
            }.fixedSize().help(store.modelError ?? "选择模型")
            Menu {
                Button("默认深度") { update { $0.effort = nil } }
                ForEach(model?.supportedReasoningEfforts ?? [], id: \.reasoningEffort) { entry in
                    Button(level(entry.reasoningEffort)) {
                        update { $0.model = model?.model; $0.effort = entry.reasoningEffort }
                    }
                }
            } label: {
                Label(level(options.effort), systemImage: "brain")
            }.fixedSize().help("思考深度").disabled(model == nil)
            Spacer(minLength: 0)
            Menu {
                Button("请求批准") { update { $0.automatic = false } }
                Button("帮我批准") { update { $0.automatic = true } }
            } label: {
                Label(options.automatic ? "帮我批准" : "请求批准", systemImage: "checkmark.shield")
            }.fixedSize().help(options.automatic ? "Codex 根据风险自动批准或拒绝，部分请求仍需确认" : "需要审批时由你决定")
        }
        .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
        .controlSize(.small).padding(.vertical, 10).frame(maxWidth: 800).padding(.horizontal, 28)
    }
}
