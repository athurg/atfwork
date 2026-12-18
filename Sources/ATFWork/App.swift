import SwiftUI

@main
struct ATFWorkApp: App {
    @State private var store = Store()
    var body: some Scene {
        Window("ATFWork", id: "main") {
            Workspace(store: store)
                .task { await store.loadModels() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    for id in Array(store.running.keys) { store.stop(id) }
                    store.save()
                }
        }
        .defaultSize(width: 1060, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建会话…") { store.chooseFolder() }.keyboardShortcut("n")
            }
        }
    }
}

struct Mark: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.22, green: 0.48, blue: 1), .indigo],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: 62, height: 62)
            .overlay(Image(systemName: "chevron.right.2").font(.system(size: 29, weight: .bold)).foregroundStyle(.white))
            .shadow(color: .indigo.opacity(0.22), radius: 12, y: 5)
    }
}

struct Workspace: View {
    @Bindable var store: Store
    var body: some View {
        NavigationSplitView {
            List(selection: $store.selected) {
                Section("会话") {
                    ForEach(store.chats) { chat in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(chat.title).lineLimit(1).fontWeight(.medium)
                                Spacer()
                                if store.approvals[chat.id]?.first != nil { Image(systemName: "hand.raised.fill").foregroundStyle(.orange) }
                                else if store.running[chat.id] != nil { ProgressView().controlSize(.mini) }
                            }
                            Label(chat.folder, systemImage: "folder").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 5).tag(chat.id).help(chat.directory)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 195, ideal: 245, max: 360)
            .toolbar {
                ToolbarItem {
                    Button("新建会话", systemImage: "square.and.pencil", action: store.chooseFolder)
                        .help("新建会话 (⌘N)")
                }
            }
        } detail: {
            if let i = store.chats.firstIndex(where: { $0.id == store.selected }) {
                Conversation(chat: $store.chats[i], store: store).id(store.chats[i].id)
            } else {
                VStack(spacing: 14) {
                    Mark().padding(.bottom, 8)
                    Text("ATFWork").font(.system(size: 30, weight: .semibold))
                    Text("选择工作目录，开始与 Codex 对话。").foregroundStyle(.secondary)
                    Button(action: store.chooseFolder) {
                        Label("选择工作目录", systemImage: "folder.badge.plus").padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 10)
                    Text("⌘ N").foregroundStyle(.tertiary).font(.caption)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 730, minHeight: 490)
        .alert("ATFWork", isPresented: Binding(get: { store.issue != nil }, set: { if !$0 { store.issue = nil } })) {
            Button("确定") { store.issue = nil }
        } message: { Text(store.issue ?? "") }
    }
}

struct Conversation: View {
    @Binding var chat: Chat
    let store: Store
    @FocusState private var focused: Bool
    var busy: Bool { store.running[chat.id] != nil }
    var body: some View {
        VStack(spacing: 0) {
            if chat.messages.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "folder").font(.system(size: 36)).foregroundStyle(.tint)
                    Text(chat.folder).font(.title.bold())
                    Text(chat.directory).foregroundStyle(.secondary).textSelection(.enabled)
                    Text("Codex 可以在此目录中读取和修改文件。").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 20) {
                            ForEach(chat.messages) { message in MessageRow(message: message) }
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
            SessionControls(chat: $chat, store: store).disabled(busy)
            HStack(alignment: .bottom, spacing: 12) {
                TextField("给 Codex 发送消息", text: $chat.draft, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 15)).lineLimit(1...10)
                    .focused($focused).padding(.vertical, 7)
                    .onKeyPress(keys: [.return]) { press in
                        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                            if editor.hasMarkedText() { return .ignored }
                            if press.modifiers.contains(.shift) {
                                editor.insertText("\n", replacementRange: editor.selectedRange())
                                return .handled
                            }
                        }
                        if press.modifiers.contains(.shift) {
                            chat.draft.append("\n")
                            return .handled
                        }
                        if !busy { store.send(chat.id) }
                        return .handled
                    }
                    .onChange(of: chat.draft) { store.scheduleSave() }
                Button {
                    if busy { store.stop(chat.id) } else { store.send(chat.id) }
                    focused = true
                } label: {
                    Image(systemName: busy ? "stop.circle.fill" : "arrow.up.circle.fill")
                        .font(.system(size: 31)).foregroundStyle(.tint)
                }
                .buttonStyle(.plain)
                .disabled(!busy && chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help(busy ? "停止" : "发送")
            }
            .padding(14)
            .background(.background, in: RoundedRectangle(cornerRadius: 19))
            .overlay(RoundedRectangle(cornerRadius: 19).stroke(.quaternary))
            .shadow(color: .black.opacity(0.06), radius: 7, y: 2)
            .frame(maxWidth: 800).padding(.horizontal, 24)
            Text("Return 发送  ·  Shift Return 换行").font(.caption).foregroundStyle(.secondary).padding(.vertical, 10)
        }
        .navigationTitle(chat.folder)
        .navigationSubtitle(chat.directory)
        .toolbar {
            Button("在访达中打开", systemImage: "folder") {
                NSWorkspace.shared.open(URL(fileURLWithPath: chat.directory))
            }
        }
        .onAppear { focused = true }
    }
}

struct MessageRow: View {
    let message: Message
    var body: some View {
        Group {
            switch message.kind {
            case .user:
                Text(message.text).padding(.horizontal, 15).padding(.vertical, 11)
                    .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 16))
                    .padding(.leading, 44).frame(maxWidth: .infinity, alignment: .trailing)
            case .assistant:
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Label("Codex", systemImage: "chevron.right.2").font(.headline)
                        CopyButton(text: message.text)
                    }
                    ForEach(Array(message.text.components(separatedBy: "```").enumerated()), id: \.offset) { n, part in
                        if n % 2 == 0 {
                            let prose = part.trimmingCharacters(in: .newlines)
                            if !prose.isEmpty {
                                Text((try? AttributedString(markdown: prose, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(prose))
                                    .lineSpacing(4)
                            }
                        } else {
                            let pieces = part.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                            let code = String(pieces.last ?? "")
                            VStack(alignment: .leading) {
                                HStack {
                                    Text(pieces.count > 1 ? String(pieces[0]) : "").foregroundStyle(.secondary)
                                    Spacer()
                                    CopyButton(text: code)
                                }
                                ScrollView(.horizontal) { Text(code).font(.system(.body, design: .monospaced)) }
                            }.padding(12).background(.quinary, in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
            case .activity:
                DisclosureGroup {
                    Text(message.text + "\n" + message.detail).font(.system(.callout, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                } label: {
                    Label(message.text, systemImage: "terminal").lineLimit(1).truncationMode(.middle)
                }.foregroundStyle(.secondary)
            case .notice:
                Label(message.text, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            }
        }.textSelection(.enabled).font(.system(size: 15))
    }
}

struct CopyButton: View {
    let text: String
    @State private var copied = false
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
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
    @Binding var chat: Chat
    let store: Store
    var options: Options { chat.options ?? Options() }
    var model: ModelOption? {
        store.models.first { $0.model == options.model } ??
            (options.model == nil ? store.models.first(where: { $0.isDefault }) : nil)
    }
    func update(_ change: (inout Options) -> Void) {
        var value = options
        change(&value)
        chat.options = value
        store.save()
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
