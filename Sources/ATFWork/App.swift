import SwiftUI
import UniformTypeIdentifiers

@main
struct ATFWorkApp: App {
    private let instanceLock = InstanceLock.acquire()
    @State private var store = Store()
    @State private var updates = UpdateChecker()
    @AppStorage("automaticUpdates") private var automaticUpdates = true
    @AppStorage("includePreview") private var includePreview = false
    var body: some Scene {
        Window(Edition.name, id: "main") {
            Workspace(store: store)
                .onAppear { UpdateInstaller.confirmStartup() }
                .task(id: [automaticUpdates, includePreview]) {
                    if automaticUpdates { await updates.monitor(store: store, includePreview: includePreview) }
                }
                .task(id: store.modelDirectory) { await store.loadModels() }
                .task { await store.refreshQuota() }
                .task { await store.monitorDirectories() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    for id in Array(store.running.keys) { store.stop(id) }
                    store.save()
                    store.discardPendingImages()
                }
        }
        .defaultSize(width: 1060, height: 740)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(updates.checking ? "正在检查更新…" : "检查更新…") {
                    Task { await updates.check(store: store, includePreview: includePreview, manual: true) }
                }
                .disabled(updates.checking)
                Menu("更新设置") {
                    Toggle("自动检查更新", isOn: $automaticUpdates)
                    Divider()
                    Picker("检查范围", selection: $includePreview) {
                        Text("仅正式版").tag(false)
                        Text("正式版及开发版").tag(true)
                    }.pickerStyle(.inline)
                }
            }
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

struct LocalTime {
    let clock, monthDay, full: String

    init(_ date: Date, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        func part(_ component: Calendar.Component) -> Int { calendar.component(component, from: date) }
        clock = String(format: "%02d:%02d", part(.hour), part(.minute))
        monthDay = String(format: "%02d/%02d", part(.month), part(.day))
        full = String(format: "%04d/", part(.year)) + monthDay + " " + clock + String(format: ":%02d", part(.second))
    }
}

extension Quota.Window {
    func resetLabel(now: Date, timeZone: TimeZone = .current) -> String {
        guard let resetsAt else { return "暂未提供" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let reset = Date(timeIntervalSince1970: resetsAt)
        let time = LocalTime(reset, timeZone: timeZone)
        let short = (windowDurationMins ?? 1440) < 1440
        let weekday = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"][calendar.component(.weekday, from: reset) - 1]
        let absolute = short ? time.clock : "\(time.monthDay) \(weekday) \(time.clock)"
        guard reset > now else { return absolute + "（已到期）" }
        if short {
            let minutes = max(1, Int(ceil((resetsAt - now.timeIntervalSince1970) / 60)))
            return absolute + "（\(minutes / 60)小时\(minutes % 60)分）"
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: reset)).day ?? 0
        return absolute + (days == 0 ? "（今天）" : "（\(days)天后）")
    }
}

struct QuotaRows: View {
    let quota: Quota
    let showingResetTimes: Bool
    let now: Date

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 5, verticalSpacing: 6) {
            if let window = quota.primary { quotaRow(window, "主额度") }
            if let window = quota.secondary { quotaRow(window, "次额度") }
        }
    }

    private func quotaRow(_ window: Quota.Window, _ fallback: String) -> some View {
        let reset = window.resetLabel(now: now)
        return GridRow {
            Text(window.label(fallback))
            if showingResetTimes {
                Text(reset)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity)
            } else {
                ProgressView(value: Double(window.remaining), total: 100)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .accessibilityHint("重置时间 " + reset)
            }
            Text("\(window.remaining)%").monospacedDigit().frame(width: 32, alignment: .trailing)
        }
    }
}

struct Sidebar: View {
    @Environment(\.colorScheme) private var colorScheme
    private let projectInset: CGFloat = 6
    @Bindable var store: Store
    @State private var showingResetTimes = false
    @State private var collapsed: Set<String> = []
    @State private var temporaryExpanded = true
    @State private var projectsExpanded = true
    @State private var hoveredChat: UUID?
    @State private var renaming: Chat?
    @State private var titleDraft = ""
    @State private var deleting: Chat?
    @State private var projectAction: (path: String, delete: Bool)?
    @State private var hoveredSection: String?

    private func filterMenu(_ binding: Binding<ChatFilter>, title: String, summary: String) -> some View {
        let isDefault = binding.wrappedValue == ChatFilter()
        return Menu {
            Toggle("显示已归档会话", isOn: binding.includeArchived)
            Divider()
            Picker("最后更新", selection: binding.days) {
                Text("不限日期").tag(0)
                Text("今天").tag(1)
                ForEach([3, 7, 14, 30, 90, 180, 365], id: \.self) { days in
                    Text("最近 \(days) 天").tag(days)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button("重置筛选") { binding.wrappedValue = ChatFilter() }
                .disabled(isDefault)
        } label: {
            Image(systemName: isDefault ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .font(.system(size: 14))
        .frame(width: 24, height: 24)
        .accessibilityLabel("筛选\(title)，\(summary)")
        .help("筛选\(title)")
        .hoverBackground(0)
        .opacity(hoveredSection == title || !isDefault ? 1 : 0)
        .allowsHitTesting(hoveredSection == title || !isDefault)
    }

    private func sectionHeader(_ title: String, expanded: Binding<Bool>, filter: Binding<ChatFilter>,
                               temporary: Bool = false) -> some View {
        let value = filter.wrappedValue
        let status = value.includeArchived ? "含归档" : "未归档"
        let range = value.days == 1 ? "今天" : "\(value.days)天"
        let summary = value.days == 0 ? status : "\(status) · \(range)"
        return HStack(spacing: 4) {
            Button { expanded.wrappedValue.toggle() } label: {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 13, weight: .semibold)).fixedSize()
                    Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if value != ChatFilter() || hoveredSection == title {
                        Text(summary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.primary)
            .help((expanded.wrappedValue ? "收起" : "展开") + title + "，" + summary)
            filterMenu(filter, title: title, summary: summary)
            if temporary {
                Button { store.begin() } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                }
                .buttonStyle(.borderless)
                .help("新建独立会话")
                .accessibilityLabel("新建独立会话")
                .hoverBackground(0)
            }
        }
        .padding(.leading, -6)
        .selectionDisabled()
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hoveredSection = title }
            else if hoveredSection == title { hoveredSection = nil }
        }

    }

    var body: some View {
        let groups = store.groupedChats
        List(selection: $store.selected) {
            // Ordinary rows avoid the sidebar style's second disclosure control on section headers.
            sectionHeader("独立会话", expanded: $temporaryExpanded, filter: $store.filters.temporary, temporary: true)
                .background(SidebarSelectionStyle())
            if temporaryExpanded { rows(groups[nil] ?? []) }
            sectionHeader("项目会话", expanded: $projectsExpanded, filter: $store.filters.projects)
                .padding(.top, 6)
            if projectsExpanded {
                ForEach(store.projects, id: \.self) { path in
                    let chats = groups[path] ?? []
                    let endsCard = collapsed.contains(path) || chats.isEmpty
                    DisclosureGroup(isExpanded: Binding(
                        get: { !collapsed.contains(path) },
                        set: { if $0 { collapsed.remove(path) } else { collapsed.insert(path) } }
                    )) {
                        rows(chats)
                    } label: {
                        projectLabel(path)
                            .padding(.trailing, projectInset)
                    }
                    .disclosureGroupStyle(ProjectDisclosureStyle(endsCard: endsCard, inset: projectInset))
                    .listRowBackground(cardBackground(first: true, last: endsCard))
                }
                .onMove { store.moveProjects(from: $0, to: $1) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            store.refreshDay()
        }
        .alert(projectAction?.delete == true ? "删除项目记录？" : "移除项目？", isPresented: Binding(
            get: { projectAction != nil }, set: { if !$0 { projectAction = nil } }
        ), presenting: projectAction) { action in
            Button(action.delete ? "删除项目记录" : "移除项目", role: .destructive) {
                store.removeProject(action.path, deleteRecords: action.delete)
            }
            Button("取消", role: .cancel) {}
        } message: { action in
            Text(action.path + "\n\n" + (action.delete
                ? "将永久删除 ATFWork 中该项目的全部会话（含归档）、草稿、排队消息和未被其他会话使用的图片。保留项目文件、工作树和 Codex 底层会话记录。"
                : "从侧栏和目录列表隐藏项目，保留文件和会话。通过「其他目录…」重新选择此目录即可恢复。"))
        }
        .alert("重命名会话", isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }
        ), presenting: renaming) { chat in
            TextField("会话标题", text: $titleDraft)
            Button("保存") { store.renameChat(chat.id, to: titleDraft) }
                .keyboardShortcut(.defaultAction)
                .disabled(titleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("取消", role: .cancel) {}
        }
        .alert("删除会话？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { chat in
            Button("删除", role: .destructive) { store.deleteChat(chat.id) }
            Button("取消", role: .cancel) {}
        } message: { chat in
            Text("将从 ATFWork 永久删除「\(chat.title)」的聊天记录、草稿和未被其他会话使用的图片。工作目录和 Codex 底层会话记录会保留。")
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(showingResetTimes && store.quota != nil ? "重置时间 · 剩余额度" : "订阅剩余额度")
                    Spacer()
                    Button {
                        Task { await store.refreshQuota() }
                    } label: {
                        Label("刷新额度", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                    }
                    .help("刷新额度").hoverBackground()
                    .disabled(store.refreshingQuota)
                }
                .foregroundStyle(.secondary)
                if let quota = store.quota {
                    TimelineView(.everyMinute) { context in
                        QuotaRows(quota: quota, showingResetTimes: showingResetTimes, now: context.date)
                    }
                } else {
                    Text(store.refreshingQuota ? "正在查询…" : "暂时无法获取额度")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 12)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
            .contentShape(Rectangle())
            .hoverBackground(0)
            .onHover { showingResetTimes = $0 }
        }
        .buttonStyle(.borderless)
        .onChange(of: store.selected) {
            if let chat = store.chats.first(where: { $0.id == store.selected }) {
                if chat.isTemporary { temporaryExpanded = true }
                else { projectsExpanded = true; collapsed.remove(chat.project) }
            }
        }
    }

    private struct ProjectDisclosureStyle: DisclosureGroupStyle {
        let endsCard: Bool
        let inset: CGFloat

        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 4) {
                Button {
                    configuration.isExpanded.toggle()
                } label: {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(configuration.isExpanded ? "收起项目" : "展开项目")
                configuration.label
            }
            .padding(.top, 4 + inset)
            .padding(.bottom, endsCard ? 4 + inset : 2)
            .selectionDisabled()
            if configuration.isExpanded { configuration.content }
        }
    }

    private func groupLabel(_ title: String, directory: String) -> some View {
        let missing = store.missingDirectories.contains(directory)
        let hint = "在此项目中新建会话"
        return HStack(spacing: 4) {
            Label {
                Text(title).font(.system(size: 13, weight: .medium))
            } icon: {
                Image(systemName: missing ? "exclamationmark.triangle.fill" : "folder")
                    .foregroundStyle(missing ? Color.orange : Color.secondary)
            }
            .foregroundStyle(missing ? Color.secondary : Color.primary)
            .lineLimit(1).truncationMode(.middle)
            .help(missing ? "目录不可用，右键可重新定位或移除项目\n" + directory : directory)
            Spacer(minLength: 0)
            Button { store.begin(in: directory) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(missing)
            .accessibilityLabel(hint)
            .help(hint)
            .hoverBackground(0)
        }
        .hoverBackground()
    }

    private func projectLabel(_ path: String) -> some View {
        let url = URL(fileURLWithPath: path)
        let duplicate = store.projects.contains { $0 != path && URL(fileURLWithPath: $0).lastPathComponent == url.lastPathComponent }
        return groupLabel(duplicate ? path : url.lastPathComponent, directory: path)
        .contextMenu {
            Button("在此项目中新建会话") { store.begin(in: path) }
                .disabled(store.missingDirectories.contains(path))
            if let i = store.projects.firstIndex(of: path) {
                Button("上移项目") { store.moveProjects(from: IndexSet(integer: i), to: i - 1) }
                    .disabled(i == 0)
                Button("下移项目") { store.moveProjects(from: IndexSet(integer: i), to: i + 2) }
                    .disabled(i == store.projects.count - 1)
            }
            Divider()
            Group {
                Button("重新定位目录…") { store.chooseProjectLocation(path) }
                Button("移除项目…") { projectAction = (path, false) }
                Button("删除项目记录…", role: .destructive) { projectAction = (path, true) }
            }.disabled(store.projectBusy(path))
        }
    }

    // Keep native list selection and keyboard navigation, but draw the highlight inside the card.
    private struct SidebarSelectionStyle: NSViewRepresentable {
        final class Anchor: NSView {
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                var ancestor = superview
                while let parent = ancestor {
                    if let table = parent as? NSTableView {
                        table.selectionHighlightStyle = .none
                        return
                    }
                    ancestor = parent.superview
                }
            }
        }

        func makeNSView(context: Context) -> Anchor { Anchor() }
        func updateNSView(_ view: Anchor, context: Context) {}
    }

    // Extend interior edges past the row so only the outside of each card casts a shadow.
    private func cardBackground(first: Bool, last: Bool) -> some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .shadow(color: .black.opacity(0.09), radius: 2, y: 1)
            .opacity(colorScheme == .light ? 0.55 : 1)
            .padding(.horizontal, 10)
            .padding(.top, first ? 4 : -14)
            .padding(.bottom, last ? 4 : -14)
            .clipped()
            .allowsHitTesting(false)
    }

    private func rows(_ chats: [Chat]) -> some View {
        ForEach(chats) { chat in
            let selected = store.selected == chat.id
            let first = chat.isTemporary && chat.id == chats.first?.id
            let last = chat.id == chats.last?.id
            let inset = chat.isTemporary ? 0 : projectInset
            HStack(spacing: 6) {
                if chat.pinnedAt != nil {
                    Image(systemName: "pin.fill")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel("已置顶")
                }
                if chat.worktreeSource != nil {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary)
                        .help("Git 工作树 " + chat.directory)
                }
                Text(chat.title).lineLimit(1)
                Spacer(minLength: 2)
                if let date = chat.updatedAt {
                    let time = LocalTime(date)
                    Text(Calendar.current.isDateInToday(date) ? time.clock : time.monthDay)
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                }
                if store.approvals[chat.id]?.first != nil {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                } else if store.running[chat.id] != nil {
                    ProgressView().controlSize(.mini)
                } else {
                    let archived = chat.archived == true
                    let action = archived ? "取消归档" : "归档会话"
                    Button { store.setArchived(!archived, for: chat.id) } label: {
                        Image(systemName: archived ? "tray.and.arrow.up" : "archivebox")
                            .font(.system(size: 13))
                            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .opacity(archived || hoveredChat == chat.id || store.selected == chat.id ? 1 : 0.45)
                    .accessibilityLabel(action)
                    .help(action)
                    .hoverBackground(0)
                }
            }
            .frame(minHeight: 28)
            .padding(.top, first ? 4 : 0)
            .padding(.horizontal, inset)
            .padding(.leading, chat.isTemporary ? 0 : 20)
            .padding(.bottom, last ? 4 + inset : 0)
            .contentShape(Rectangle())
            .tag(chat.id)
            .help(chat.title)
            .contextMenu {
                Button(chat.pinnedAt == nil ? "置顶会话" : "取消置顶",
                       systemImage: chat.pinnedAt == nil ? "pin" : "pin.slash") {
                    store.setPinned(chat.pinnedAt == nil, for: chat.id)
                }
                .disabled(chat.archived == true)
                Button("重命名…", systemImage: "pencil") {
                    titleDraft = chat.title
                    renaming = chat
                }
                Button(chat.archived == true ? "取消归档" : "归档会话",
                       systemImage: chat.archived == true ? "tray.and.arrow.up" : "archivebox") {
                    store.setArchived(chat.archived != true, for: chat.id)
                }
                .disabled(store.running[chat.id] != nil)
                Button("清除已授权权限") { store.clearGrants(chat.id) }
                    .disabled(!store.hasGrants(chat.id))
                    .help("清除本轮和本会话的自动批准记录，已授予的权限可能持续到本轮结束。")
                Divider()
                Button("删除会话…", systemImage: "trash", role: .destructive) { deleting = chat }
                    .disabled(store.running[chat.id] != nil)
            }
            .onHover { inside in
                if inside { hoveredChat = chat.id }
                else if hoveredChat == chat.id { hoveredChat = nil }
            }
            .listRowBackground(
                cardBackground(first: first, last: last)
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(selected ? Color.accentColor.opacity(0.20) : Color.primary.opacity(hoveredChat == chat.id ? 0.06 : 0))
                            .padding(.horizontal, 13)
                            .padding(.top, first ? 7 : 1)
                            .padding(.bottom, last ? 7 + inset : 1)
                            .animation(.easeOut(duration: 0.12), value: hoveredChat == chat.id)
                    }
            )
        }
    }
}

// Own divider drags so AppKit never enters its interactive collapse mode.
struct SidebarResizePolicy: NSViewRepresentable {
    static let minimum: CGFloat = 260
    static let maximum: CGFloat = 360

    final class Anchor: NSView {
        private var monitor: Any?
        private weak var split: NSSplitView?
        private var grabOffset: CGFloat?

        override func viewWillMove(toWindow next: NSWindow?) {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            grabOffset = nil
            super.viewWillMove(toWindow: next)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            apply()
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
            ) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                return self.handle(event.type, at: event.locationInWindow) ? nil : event
            }
        }

        func handle(_ type: NSEvent.EventType, at location: NSPoint) -> Bool {
            if type == .leftMouseDown { grabOffset = nil }
            guard let split,
                  let sidebar = split.arrangedSubviews.first else { return false }
            let point = split.convert(location, from: nil)
            if type == .leftMouseDown {
                let offset = point.x - sidebar.frame.maxX
                guard !sidebar.isHidden, sidebar.frame.width > 0, split.bounds.contains(point),
                      offset >= -5, offset <= split.dividerThickness + 5 else { return false }
                grabOffset = offset
                return true
            }
            guard let grabOffset else { return false }
            if type == .leftMouseUp {
                self.grabOffset = nil
            } else {
                let width = min(SidebarResizePolicy.maximum, max(SidebarResizePolicy.minimum, point.x - grabOffset))
                split.setPosition(width, ofDividerAt: 0)
            }
            return true
        }

        func apply() {
            var ancestor = superview
            while let view = ancestor {
                if let split = view as? NSSplitView,
                   let controller = split.delegate as? NSSplitViewController,
                   let sidebar = controller.splitViewItems.first, sidebar.behavior == .sidebar {
                    self.split = split
                    if sidebar.canCollapse { sidebar.canCollapse = false }
                    return
                }
                ancestor = view.superview
            }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.apply() }
}

struct Workspace: View {
    @Bindable var store: Store
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var sidebarWidth: CGFloat = 270
    @State private var dropping = false

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            Sidebar(store: store)
                .background(SidebarResizePolicy())
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    if width >= SidebarResizePolicy.minimum { sidebarWidth = width }
                }
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(min: SidebarResizePolicy.minimum, ideal: 270, max: SidebarResizePolicy.maximum)
        } detail: {
            Group {
                if let chat = store.chats.first(where: { $0.id == store.selected }) {
                    Conversation(chat: Binding(
                        get: { store.chats.first { $0.id == chat.id } ?? chat },
                        set: { value in
                            if let i = store.chats.firstIndex(where: { $0.id == chat.id }) {
                                store.chats[i] = value
                            }
                        }
                    ), store: store).id(chat.id)
                } else {
                    NewConversation(store: store)
                }
            }
            .overlay(alignment: .top) {
                if currentDirectory != nil {
                    // Extend only the detail column's background into the title bar.
                    Divider()
                        .background(Color(nsColor: .windowBackgroundColor), ignoresSafeAreaEdges: .top)
                        .allowsHitTesting(false)
                }
            }
        }
        .toolbar(.visible, for: .windowToolbar)
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar {
            if let path = currentDirectory {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        openDirectory(path, with: "com.apple.Terminal", name: "终端")
                    } label: {
                        Image(systemName: "terminal")
                    }
                    .accessibilityLabel("在终端中打开")
                    .help("在终端中打开当前目录")
                    .hoverBackground()
                    Button {
                        openDirectory(path, with: "com.apple.finder", name: "Finder")
                    } label: {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app"))
                            .renderingMode(.original).resizable().frame(width: 20, height: 20)
                    }
                    .accessibilityLabel("在 Finder 中打开")
                    .help("在 Finder 中打开当前目录")
                    .hoverBackground()
                }
            } else {
                // macOS collapses an empty toolbar even when visibility is explicit.
                ToolbarItem(placement: .primaryAction) {
                    Color.clear.frame(width: 1, height: 20)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .background(TitlebarControls(columns: $columns, store: store, sidebarWidth: sidebarWidth))
        .frame(minWidth: 730, minHeight: 490)
        .onDrop(of: [.fileURL, .image], isTargeted: $dropping) { providers in
            let target = store.selected
            guard target != nil || !store.creatingWorktree else { return false }
            Task { @MainActor in
                let input = await DroppedInput.read(providers)
                store.acceptDrop(input, target: target)
            }
            return true
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.accentColor.opacity(0.06))
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(6)
                    .overlay {
                        Label("松开以添加图片或文件路径", systemImage: "plus.circle")
                            .padding().background(.regularMaterial, in: Capsule())
                    }
                    .allowsHitTesting(false)
            }
        }
        .alert("独立会话的工作目录已不可用", isPresented: Binding(
            get: { store.missingTemporary != nil },
            set: { if !$0 { store.missingTemporary = nil } }
        ), presenting: store.missingTemporary) { id in
            Button("创建空工作目录") { store.restoreTemporary(id) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("聊天记录会保留。新目录为空，原来的文件不会恢复。")
        }
        .alert(Edition.name, isPresented: Binding(get: { store.issue != nil }, set: { if !$0 { store.issue = nil } })) {
            Button("确定") { store.issue = nil }
        } message: { Text(store.issue ?? "") }
    }

    private var currentDirectory: String? {
        guard let id = store.selected else { return nil }
        return store.chats.first { $0.id == id }?.directory
    }

    private func openDirectory(_ path: String, with identifier: String, name: String) {
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isFolder), isFolder.boolValue else {
            store.checkDirectory(store.selected)
            if store.missingTemporary != nil { return }
            store.issue = "目录不存在或无法访问。\n" + directory.path
            return
        }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
            store.issue = "找不到" + name
            return
        }
        Task {
            do {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                _ = try await NSWorkspace.shared.open([directory], withApplicationAt: app, configuration: config)
            } catch {
                store.issue = "无法使用" + name + "打开目录。\n" + error.localizedDescription
            }
        }
    }
}

struct NewConversation: View {
    @Bindable var store: Store

    var body: some View {
        VStack(spacing: 0) {
            Mark().padding(.bottom, 18)
            Text("今天想做什么？").font(.system(size: 26, weight: .semibold))
            Menu {
                Button("独立会话", systemImage: "bubble.left") { store.begin() }
                if !store.projects.isEmpty {
                    Divider()
                    ForEach(store.projects, id: \.self) { path in
                        Button {
                            store.begin(in: path)
                        } label: {
                            Label((path as NSString).abbreviatingWithTildeInPath,
                                  systemImage: store.missingDirectories.contains(path) ? "exclamationmark.triangle" :
                                    (store.pending.directory == path ? "checkmark" : "folder"))
                        }.disabled(store.missingDirectories.contains(path))
                    }
                }
                Divider()
                Button("其他目录…", systemImage: "folder.badge.plus", action: store.chooseFolder)
            } label: {
                Label(store.pending.directory.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "选择项目或目录",
                      systemImage: "folder")
                    .lineLimit(1).truncationMode(.middle)
            }
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 260).hoverBackground()
            .padding(.top, 20)
            Text(store.pending.directory ?? "未选择目录，发送后将创建独立会话。")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                .help(store.pending.directory ?? "独立会话的工作目录会保存在应用数据目录中。")
                .padding(.horizontal, 24).padding(.vertical, 10)
            if let path = store.pending.directory, store.missingDirectories.contains(path) {
                Label("目录不可用，请恢复或重新选择目录", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else if store.pending.directory != nil {
                VStack(spacing: 6) {
                    if store.creatingWorktree {
                        ProgressView("正在创建 Git 工作树…").controlSize(.small)
                    } else {
                        Toggle("使用 Git worktree 隔离会话", isOn: $store.pending.useWorktree)
                            .toggleStyle(.checkbox)
                    }
                    if store.pending.useWorktree {
                        Text("从 HEAD 创建新分支，不含未提交的改动。删除会话后保留工作树和分支。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.bottom, 8)
            }
            MessageInput(store: store, directory: store.pending.directory, text: $store.pending.text, images: $store.pending.images,
                         settings: $store.pending.options, editingDefaults: true, busy: false, action: store.sendFirstMessage)
                .id(store.pending.directory)
        }
        .disabled(store.creatingWorktree)
        .frame(maxWidth: 720).frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
        .navigationTitle("")
        .navigationSubtitle("")
    }
}

struct MessageInput: View {
    let store: Store
    let directory: String?
    @Binding var text: String
    @Binding var images: [Attachment]?
    @Binding var settings: Options?
    var editingDefaults = false
    var suggestion: Binding<String?> = .constant(nil)
    let busy: Bool
    var chatID: UUID? = nil
    let action: () -> Void
    @State private var preview = false
    @State private var error: String?

    private func insertImmediately() {
        guard let chatID, store.canInsert(chatID) else { return }
        preview = false
        store.send(chatID, insert: true)
    }

    private func addImages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.prompt = "添加图片"
        guard panel.runModal() == .OK else { return }
        var result = images ?? []
        for url in panel.urls {
            do { result.append(try Attachment(data: Data(contentsOf: url))) }
            catch { self.error = error.localizedDescription }
        }
        images = result
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let unavailable = directory.map(store.missingDirectories.contains) ?? false
        let shortcut: (() -> Void)? = busy && !unavailable ? { insertImmediately() } : nil
        let empty = images?.isEmpty != false && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 6) {
            Thumbnails(images: images ?? []) { image in
                images?.removeAll { $0.id == image.id }
                store.discardIfUnused(image)
            }
            if preview {
                ScrollView {
                    MarkdownView(text, directory: directory).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 160).textSelection(.enabled).padding(5)
            } else {
                let hint = !busy && text.isEmpty && images?.isEmpty != false ? suggestion.wrappedValue : nil
                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: hint ?? (busy ? "继续输入，回车排队…" : "给 Codex 发送消息…"))
                                .fixedSize(horizontal: false, vertical: true)
                            if hint != nil {
                                Text("Tab ⇥").font(.caption).fixedSize()
                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
                            }
                        }
                        .foregroundStyle(hint == nil ? .tertiary : .secondary)
                        .padding(.horizontal, 5).padding(.vertical, 7).allowsHitTesting(false)
                    }
                    Composer(text: $text, images: $images, error: $error,
                             suggestion: hint == nil ? .constant(nil) : suggestion,
                             insertImmediately: shortcut, submit: action)
                }
                .frame(minHeight: 44, alignment: .top)
            }
            if busy, let chatID, !empty, !unavailable {
                HStack {
                    Spacer()
                    Button("立即插入 ⌘↩", action: insertImmediately)
                        .disabled(!store.canInsert(chatID))
                        .help("Command + Enter 将补充内容直接发给正在执行的任务")
                    Button("排队 ↩") {
                        preview = false
                        action()
                    }
                    .buttonStyle(.borderedProminent)
                    .help("本轮成功结束后按顺序发送")
                }.controlSize(.small)
            }
            HStack(spacing: 8) {
                Button(action: addImages) {
                    Image(systemName: "plus").font(.system(size: 17, weight: .medium)).frame(width: 26, height: 28)
                }.help("添加图片").hoverBackground()
                SessionControls(settings: $settings, store: store, editingDefaults: editingDefaults).disabled(busy)
                Button { preview.toggle() } label: {
                    Image(systemName: preview ? "pencil" : "eye").frame(width: 26, height: 28)
                }.help(preview ? "编辑 Markdown" : "预览 Markdown")
                    .hoverBackground(0).disabled(text.isEmpty && !preview)
                Button {
                    preview = false
                    if busy, let chatID { store.stop(chatID) } else { action() }
                } label: {
                    Image(systemName: busy ? "stop.fill" : "arrow.up")
                        .font(.system(size: busy ? 12 : 16, weight: .semibold))
                        .foregroundStyle(.white).frame(width: 29, height: 29)
                        .background(Color.blue, in: Circle())
                }
                .disabled(!busy && (unavailable || empty))
                .hoverBackground(2).help(busy ? "停止" : "Return 发送，Shift Return 换行")
            }
            .buttonStyle(.plain)
        }
        .font(.system(size: 15))
        .padding(10)
        .background(.background, in: shape)
        .overlay(shape.stroke(.quaternary, lineWidth: 0.8))
        .shadow(color: .black.opacity(0.07), radius: 14, y: 3)
        .frame(maxWidth: 800).padding(.horizontal, 26).padding(.vertical, 14)
        .alert("图片导入失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") { error = nil }
        } message: { Text(error ?? "") }
    }
}

private struct ApprovalCard: View {
    let request: Approval
    let decide: (ApprovalDecision) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(request.info.title, systemImage: "hand.raised").bold()
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: request.info.detail).lineSpacing(4).textSelection(.enabled)
                    DisclosureGroup("技术详情", isExpanded: $expanded) {
                        Text(verbatim: request.info.raw).font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: expanded ? 220 : 112)
            if request.info.key != nil {
                Text("仅自动批准相同请求。此轮到本次回复结束，会话授权在退出应用后失效。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack { actions }.fixedSize()
                VStack(alignment: .leading) { actions }
            }.frame(maxWidth: .infinity, alignment: .trailing)
        }.padding(12).background(.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private var actions: some View {
        Button("拒绝") { decide(.deny) }
        if request.info.key != nil {
            Button("批准整个会话") { decide(.session) }
            Button("批准此轮") { decide(.turn) }
        }
        Button("批准此次") { decide(.once) }.buttonStyle(.borderedProminent)
    }
}

struct Conversation: View {
    @Binding var chat: Chat
    let store: Store
    var busy: Bool { store.running[chat.id] != nil }
    private struct TranscriptRow: Identifiable {
        struct ID: Hashable {
            let message: UUID
            let offset: Int
        }
        let block: TranscriptBlock
        let section: Range<Int>?
        var id: ID { ID(message: block.id, offset: section?.lowerBound ?? 0) }
        var continuation: Bool { (section?.lowerBound ?? 0) > 0 }
    }

    // Use one lazy stack so message and Markdown sections share a scroll position.
    private var transcriptRows: [TranscriptRow] {
        let streaming = store.progress[chat.id]?.streamingReplies
        return TranscriptBlock.group(chat.messages).flatMap { block -> [TranscriptRow] in
            let message = block.first
            if !pendingHistory.contains(message.id), Self.isLongReply(message), streaming?.contains(message.id) != true {
                let text = message.replyText
                let ranges: [Range<Int>]
                if let ready = prepared[message.id], ready.text == text {
                    ranges = ready.ranges
                } else {
                    ranges = MarkdownView(text, directory: chat.directory).sections
                }
                if ranges.count > 3 {
                    return ranges.map { TranscriptRow(block: block, section: $0) }
                }
            }
            return [TranscriptRow(block: block, section: nil)]
        }
    }

    private struct Sections {
        let text: String
        let ranges: [Range<Int>]
    }
    @State private var prepared: [UUID: Sections] = [:]
    @State private var pendingHistory: Set<UUID> = []
    @State private var showHistory = false

    private static func isLongReply(_ message: Message) -> Bool {
        message.kind == .assistant && message.text.utf8.count > 2048
    }

    private func prepareHistory() async {
        let directory = chat.directory
        let streaming = store.progress[chat.id]?.streamingReplies
        let blocks = TranscriptBlock.group(chat.messages)
        var ready = prepared

        // Resolve cache hits before the first suspension. Consecutive tool calls count as one block.
        let pages = [blocks.suffix(6), blocks.dropLast(6)].map { page in
            page.reversed().compactMap { block -> Message? in
                let message = block.first
                guard Self.isLongReply(message), streaming?.contains(message.id) != true else { return nil }
                let text = message.replyText
                guard ready[message.id]?.text != text else { return nil }
                guard let hit = MarkdownView.cached(text, directory: directory) else { return message }
                ready[message.id] = Sections(text: text, ranges: hit.sections)
                return nil
            }
        }
        prepared = ready
        pendingHistory = Set(pages.joined().map(\.id))

        for page in pages {
            var replies = page[...]
            while !replies.isEmpty {
                guard !Task.isCancelled else { return }
                let batch = replies.prefix(16)
                replies = replies.dropFirst(batch.count)
                await withTaskGroup(of: (UUID, String, MarkdownDocument).self) { group in
                    for message in batch {
                        let id = message.id, text = message.replyText
                        group.addTask { (id, text, MarkdownDocument(text, directory: directory)) }
                    }
                    for await (id, text, document) in group {
                        guard !Task.isCancelled else { return }
                        MarkdownView.store(document, for: text, directory: directory)
                        ready[id] = Sections(text: text, ranges: document.sections)
                    }
                }
                guard !Task.isCancelled else { return }
                // Publish once per batch, since each update rebuilds the transcript rows.
                prepared = ready
                pendingHistory.subtract(batch.map(\.id))
            }
            showHistory = true
        }
    }

    private struct Layout: Equatable {
        let content: CGSize
        let viewport: CGSize
        let nearBottom: Bool
        let loadingHistory: Bool
    }
    @State private var lastLayout: Layout?
    var body: some View {
        VStack(spacing: 0) {
            if chat.messages.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: chat.isTemporary ? "bubble.left" : "folder").font(.system(size: 36)).foregroundStyle(.tint)
                    Text(chat.isTemporary ? "独立会话" : chat.folder).font(.title.bold())
                    if chat.isTemporary {
                        Text("可通过右上角的 Finder 按钮查看工作目录。")
                            .foregroundStyle(.secondary)
                    } else {
                        Text(chat.directory).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Text("Codex 可以在此目录中读取和修改文件。").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !showHistory {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let loadingHistory = !pendingHistory.isEmpty
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(transcriptRows) { row in
                                let block = row.block
                                VStack(alignment: .leading, spacing: 0) {
                                    if pendingHistory.contains(block.first.id) {
                                        ProgressView().controlSize(.small)
                                    } else if block.first.kind == .activity {
                                        ToolGroup(block: block, active: busy && block.items.last?.id == chat.messages.last?.id,
                                                  liveActivities: store.progress[chat.id]?.liveActivities ?? [])
                                    } else {
                                        MessageRow(message: block.first, directory: chat.directory, section: row.section,
                                                   streaming: store.progress[chat.id]?.streamingReplies.contains(block.first.id) == true)
                                    }
                                }
                                .padding(.top, row.continuation ? 7 : 20)
                            }
                            if busy, let progress = store.progress[chat.id] {
                                TurnStatus(progress: progress, waiting: store.approvals[chat.id]?.first != nil).padding(.top, 20)
                            }
                            Color.clear.frame(height: 26).id("bottom")
                        }
                        .frame(maxWidth: 800).padding(.horizontal, 26).padding(.top, 6).frame(maxWidth: .infinity)
                        .onGeometryChange(for: Layout?.self) { proxy in
                            proxy.bounds(of: .scrollView).map {
                                Layout(content: proxy.size, viewport: $0.size,
                                       nearBottom: proxy.size.height - $0.maxY <= 48, loadingHistory: loadingHistory)
                            }
                        } action: { layout in
                            guard let layout else { return }
                            let previous = lastLayout
                            lastLayout = layout
                            // Decide from the position before reflow, even for a multi-screen delta.
                            if previous == nil || ((busy || previous?.loadingHistory == true) && previous?.nearBottom == true &&
                                (previous?.content != layout.content || previous?.viewport != layout.viewport)) {
                                reader.scrollTo("bottom", anchor: .bottom)
                            }
                        }
                    }
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: chat.messages.count) {
                        if lastLayout?.nearBottom != false || chat.messages.last?.kind == .user {
                            reader.scrollTo("bottom", anchor: .bottom)
                        }
                    }
                    .onChange(of: busy) {
                        if lastLayout?.nearBottom != false { reader.scrollTo("bottom", anchor: .bottom) }
                    }
                }
            }
            if let request = store.approvals[chat.id]?.first {
                ApprovalCard(request: request) { store.decide(chat.id, request, $0) }
                    .id(request.id)
                    .frame(maxWidth: 800).padding(.horizontal, 24)
            }
            if !chat.isTemporary && store.missingDirectories.contains(chat.directory) {
                HStack {
                    Label(chat.worktreeSource == nil ? "项目目录不可用" : "工作树不可用，请恢复原目录",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).help(chat.directory)
                    if chat.worktreeSource == nil {
                        Button("重新定位目录…") { store.chooseProjectLocation(chat.project) }
                            .disabled(store.projectBusy(chat.project))
                    }
                }.padding(.vertical, 6)
            }
            if let queue = chat.queued, !queue.isEmpty {
                VStack(spacing: 5) {
                    HStack {
                        Text("待发送 · \(queue.count)").foregroundStyle(.secondary)
                        Spacer()
                        if !busy && !store.missingDirectories.contains(chat.directory) { Button("继续发送") { store.resumeQueue(chat.id) } }
                    }
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(queue) { message in
                                HStack {
                                    if let images = message.images, !images.isEmpty {
                                        Label("\(images.count)", systemImage: "photo")
                                    }
                                    Text(verbatim: message.text).lineLimit(1).help(message.text)
                                    Spacer()
                                    if store.inserting[chat.id] == message.id {
                                        Text("插入中…").foregroundStyle(.secondary)
                                    } else if busy {
                                        Button("立即插入") { store.insertQueued(chat.id, message.id) }
                                            .controlSize(.small)
                                            .disabled(!store.canInsert(chat.id) || store.missingDirectories.contains(chat.directory))
                                    }
                                    Button { store.removeQueued(chat.id, message) } label: {
                                        Image(systemName: "xmark.circle")
                                    }.buttonStyle(.plain).help("移除消息").disabled(store.inserting[chat.id] == message.id)
                                }.frame(height: 22)
                            }
                        }
                    }.frame(height: CGFloat(min(queue.count, 3) * 26))
                }.font(.callout).frame(maxWidth: 760).padding(.horizontal, 32)
            }
            MessageInput(store: store, directory: chat.directory, text: $chat.draft, images: $chat.draftImages, settings: $chat.options,
                         suggestion: $chat.suggestion, busy: busy, chatID: chat.id) {
                store.send(chat.id)
            }
            .onChange(of: chat.options) { store.save() }
            .onChange(of: chat.suggestion) { store.scheduleSave() }
            .onChange(of: chat.draftImages) { store.scheduleSave() }
            .onChange(of: chat.draft) { store.scheduleSave() }
            if let usage = chat.usage { UsageFooter(usage: usage).padding(.top, -8) }
        }
        .task { await prepareHistory() }
        .navigationTitle(chat.title)
        .navigationSubtitle(chat.isTemporary ? "" : chat.directory)
    }
}

struct MessageTime: View {
    let message: Message
    var running = false

    var body: some View {
        if let date = message.timestamp {
            let time = LocalTime(date)
            let clock = Calendar.current.isDateInToday(date) ? time.clock : time.monthDay + " " + time.clock
            let prefix = message.kind == .user ? "发送 " : (running || message.itemDuration != nil) ? "开始 " : ""
            let item = message.itemDuration.map { (message.kind == .assistant ? "生成 " : "用时 ") + Message.durationLabel($0) }
            let summary = [
                message.elapsed.map { "本轮 " + Message.durationLabel($0) },
                message.thinkingDuration.map { "思考 " + Message.durationLabel($0) },
                message.toolDuration.map { "工具 " + Message.durationLabel($0) }
            ].compactMap { $0 }.joined(separator: " · ")
            VStack(alignment: .leading, spacing: 3) {
                if running {
                    TimelineView(.periodic(from: date, by: 1)) { tick in
                        Text(prefix + clock + " · 进行中 " + Message.durationLabel(tick.date.timeIntervalSince(date)))
                    }
                } else {
                    Text([prefix + clock, item].compactMap { $0 }.joined(separator: " · "))
                }
                if !summary.isEmpty { Text(summary) }
            }
            .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            .help(prefix + time.full + (message.itemDuration.map { "\n结束 " + LocalTime(date.addingTimeInterval($0)).full } ?? ""))
        }
    }
}

// Coalesce deltas without delaying the first frame or the completed reply.
private struct ReplyMarkdown: View {
    let text: String
    let directory: String
    let section: Range<Int>?
    let streaming: Bool
    @State private var displayed: String?
    @State private var pending: String?

    var body: some View {
        MarkdownView(streaming ? displayed ?? text : text, directory: directory, streaming: streaming, section: section)
            .equatable()
            .onChange(of: text) {
                if streaming { pending = text }
            }
            .task(id: streaming) {
                guard streaming else {
                    displayed = nil
                    pending = nil
                    return
                }
                displayed = text
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                    if let pending {
                        displayed = pending
                        self.pending = nil
                    }
                }
            }
    }
}

struct MessageRow: View {
    let message: Message
    let directory: String
    let section: Range<Int>?
    let streaming: Bool
    @State private var hovering = false
    var body: some View {
        VStack(alignment: message.kind == .user ? .trailing : .leading, spacing: 7) {
            if message.kind != .user && (section?.lowerBound ?? 0) == 0 { MessageTime(message: message) }
            switch message.kind {
            case .user:
                VStack(alignment: .leading, spacing: 7) {
                    Thumbnails(images: message.images ?? [])
                    if !message.text.isEmpty { MarkdownView(message.text, directory: directory).equatable() }
                }.fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 15).padding(.vertical, 11)
                    .background(Color.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 21))
                    .frame(maxWidth: 560, alignment: .trailing).padding(.leading, 44)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            case .assistant:
                let reply = message.replyText
                ReplyMarkdown(text: reply, directory: directory, section: section, streaming: streaming)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.trailing, 22)
                    .overlay(alignment: .topTrailing) {
                        CopyButton(text: reply).opacity(hovering ? 1 : 0)
                    }
                    .onHover { hovering = $0 }
                    .contextMenu { Button("复制回复") { copyText(reply) } }
            case .activity:
                EmptyView()
            case .notice:
                Label(message.text, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            }
            if message.kind == .user { MessageTime(message: message) }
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
        .buttonStyle(.borderless).help("复制").hoverBackground()
    }
}

struct SessionControls: View {
    @Binding var settings: Options?
    let store: Store
    let editingDefaults: Bool
    var options: Options { settings ?? (editingDefaults ? store.newChatOptions : Options()) }
    var modelID: String? { options.model ?? store.defaultModelID }
    var model: ModelOption? { store.models.first { $0.model == modelID } }
    var modelName: String { model?.displayName ?? modelID ?? (store.modelError == nil ? "读取模型…" : "模型不可用") }
    func update(defaults edits: [String: String?] = [:], _ change: (inout Options) -> Void) {
        var value = options
        change(&value)
        settings = value
        if editingDefaults && !edits.isEmpty { store.saveNewChatDefaults(edits) }
    }
    func level(_ key: String?) -> String {
        guard let key else { return "默认深度" }
        return ["none":"关闭","minimal":"最低","low":"低","medium":"中","high":"高","xhigh":"极高"][key] ?? key
    }
    private var speedMenu: some View {
        let tier = store.speedTier(for: options) ?? "default"
        let fastAvailable = model?.supportsFast == true
        return Menu {
            Picker("响应速度", selection: Binding(get: { tier }, set: { value in
                update(defaults: ["service_tier": value]) { $0.serviceTier = value }
            })) {
                Text("普通").tag("default")
                Text("快速（消耗更多额度）").tag("priority").disabled(!fastAvailable)
            }
            .pickerStyle(.inline)
            if !fastAvailable { Text("当前模型未提供快速模式") }
        } label: {
            Text(tier == "priority" ? "快速" : tier == "default" ? "普通" : tier)
                .foregroundStyle(tier == "priority" ? Color.accentColor : Color.secondary)
        }
        .fixedSize().hoverBackground().disabled(model == nil)
        .help("响应速度独立于思考深度。快速模式可能消耗更多额度。")
    }

    private var modelMenu: some View {
        Menu {
            Button("跟随 Codex 配置（\(store.defaultModelID ?? "自动")）") { update { $0.model = nil; $0.effort = nil } }
            ForEach(store.models) { entry in
                Button(entry.displayName) {
                    update(defaults: ["model": entry.model, "model_reasoning_effort": entry.defaultReasoningEffort]) {
                        $0.model = entry.model
                        $0.effort = entry.defaultReasoningEffort
                    }
                }
            }
            Divider()
            Button("刷新模型列表") { Task { await store.loadModels() } }
        } label: {
            Label(modelName, systemImage: "bolt.fill").lineLimit(1)
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Menu {
                Button("请求批准") { update(defaults: ["approvals_reviewer": "user"]) { $0.automatic = false } }
                Button("帮我批准") { update(defaults: ["approvals_reviewer": "auto_review"]) { $0.automatic = true } }
            } label: {
                Text(options.automatic ? "帮我批准" : "请求批准").foregroundStyle(.secondary)
            }.fixedSize().hoverBackground().help(options.automatic ? "Codex 根据风险自动批准或拒绝，部分请求仍需确认" : "需要审批时由你决定")
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                modelMenu.fixedSize()
                modelMenu
            }
            .hoverBackground()
            .help(store.modelError ?? "选择模型 · " + modelName)
            speedMenu
            Menu {
                Button("默认深度") { update(defaults: ["model_reasoning_effort": nil]) { $0.effort = nil } }
                ForEach(model?.supportedReasoningEfforts ?? [], id: \.reasoningEffort) { entry in
                    Button(level(entry.reasoningEffort)) {
                        update(defaults: ["model": model?.model, "model_reasoning_effort": entry.reasoningEffort]) {
                            $0.model = model?.model
                            $0.effort = entry.reasoningEffort
                        }
                    }
                }
            } label: {
                Text(level(options.effort ?? (options.model == nil ? store.configuredEffort : nil) ?? model?.defaultReasoningEffort)).foregroundStyle(.secondary)
            }.fixedSize().help("思考深度").hoverBackground().disabled(model == nil)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .font(.system(size: 13))
        .fixedSize(horizontal: false, vertical: true)
    }
}
