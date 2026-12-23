import Testing
import Foundation
import AppKit
@testable import ATFWork

@MainActor @Test func savesNewChatDefaultsWithoutCreatingThread() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let file = root.appending(path: "chats.json")
    let tool = root.appending(path: "fake")
    try #"""
    #!/usr/bin/python3
    import json, os, pathlib, sys
    def read():
        return json.loads(sys.stdin.readline())
    def send(request, result):
        print(json.dumps(dict(id=request["id"], result=result)), flush=True)
    send(read(), {})
    assert read()["method"] == "initialized"
    request = read()
    config = pathlib.Path(os.environ["CODEX_HOME"]) / "written.json"
    if request["method"] == "config/batchWrite":
        settings = {}
        for edit in request["params"]["edits"]:
            assert edit["mergeStrategy"] == "replace"
            settings[edit["keyPath"]] = edit["value"]
        config.write_text(json.dumps(settings))
        send(request, {"status": "ok"})
    else:
        assert request["method"] == "model/list"
        send(request, {"data": [{"model":"test","displayName":"Test","isDefault":True,"defaultReasoningEffort":"low","supportedReasoningEfforts":[]}]})
        request = read()
        assert request["method"] == "config/read"
        send(request, {"config": json.loads(config.read_text())})
    """#.write(to: tool, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
    let store = Store(file: file, binary: tool.path)
    store.saveNewChatDefaults(["service_tier": "default", "model": "test", "model_reasoning_effort": "high"])
    store.saveNewChatDefaults(["model_reasoning_effort": nil, "approvals_reviewer": "user"])
    await store.loadModels()
    let config = root.appending(path: "Codex/written.json")
    let settings = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any])
    #expect(settings["model"] as? String == "test")
    #expect(settings["model_reasoning_effort"] is NSNull)
    #expect(settings["approvals_reviewer"] as? String == "user")
    #expect(store.defaultModelID == "test")
    #expect(store.newChatOptions.serviceTier == "default")
    #expect(!store.newChatOptions.automatic)
    #expect(store.issue == nil)
    #expect(!fm.fileExists(atPath: file.path))
    #expect(store.chats.isEmpty)
}

@MainActor @Test func concurrentAndResume() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let fm = FileManager.default
    let folders = ["first folder", "中文"].map { root.appending(path: $0) }
    for folder in folders { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
    defer { try? fm.removeItem(at: root) }
    let file = root.appending(path: "store.json")
    let tool = root.appending(path: "fake")
    try #"""
    #!/usr/bin/python3
    import os,sys,json
    def read():
        return json.loads(sys.stdin.readline())
    def send(**obj):
        print(json.dumps(obj), flush=True)
    if sys.argv[1]=="exec":
        assert "--ephemeral" in sys.argv and "read-only" in sys.argv
        excerpt=json.loads(sys.stdin.read().splitlines()[-1])
        assert excerpt["question"]==excerpt["answer"]
        with open(sys.argv[sys.argv.index("--output-last-message")+1],"w") as f:
            f.write("标题 "+excerpt["question"])
        sys.exit()
    assert sys.argv[1:]==["app-server"]
    home=os.environ["CODEX_HOME"]
    assert os.path.samefile(home,os.path.join(os.path.dirname(sys.argv[0]),"Codex"))
    assert os.environ["CODEX_SQLITE_HOME"]==home
    assert read()["method"]=="initialize"
    send(id=1,result={})
    assert read()["method"]=="initialized"
    r=read()
    if r["method"]=="account/rateLimits/read":
        assert "threadId" not in r["params"]
        send(id=r["id"],result=dict(rateLimits=dict(primary=dict(usedPercent=15,windowDurationMins=300,resetsAt=1800000000))))
        sys.exit()
    if r["method"]=="model/list":
        send(id=2,result={"data":[dict(model="test",displayName="Test",serviceTiers=[dict(id="priority")],isDefault=True,defaultReasoningEffort="low",supportedReasoningEfforts=[dict(reasoningEffort="high")])]})
        query=read()
        assert query["method"]=="config/read" and os.path.samefile(query["params"]["cwd"],os.getcwd())
        send(id=query["id"],result=dict(config=dict(model="configured",model_reasoning_effort="high")))
        sys.exit()
    token=os.path.basename(os.getcwd())
    resume=r["method"]=="thread/resume"
    a=r["params"]
    assert "<!--atf-next:" in a["developerInstructions"]
    assert a["sandbox"]=="workspace-write" and os.path.samefile(a["cwd"],os.getcwd())
    assert a["approvalPolicy"]=="on-request"
    if resume:
        assert a["threadId"]==token and a["approvalsReviewer"]=="user" and a["model"]=="test"
    else:
        assert a["approvalsReviewer"]=="auto_review"
    send(id=3,result=dict(thread=dict(id=token),model="gpt-6.3-astra"))
    turn=read()
    b=turn["params"]
    assert turn["method"]=="turn/start" and b["threadId"]==token
    assert b["approvalsReviewer"]==a["approvalsReviewer"]
    if resume: assert b["effort"]=="high" and b["model"]=="test"
    if b["input"][0]["type"]=="localImage":
        assert len(b["input"])==1 and b["input"][0]["path"].endswith(".png")
        prompt="image only"
    else:
        prompt=b["input"][0]["text"]
        if prompt=="again":
            assert b["serviceTierForTurn"]=="priority"
            assert b["input"][1]["type"]=="localImage"
    send(id=4,result=dict(turn=dict(id="current")))
    counts=dict(inputTokens=1000,cachedInputTokens=600,cacheWriteInputTokens=100,outputTokens=100,reasoningOutputTokens=50,totalTokens=1100)
    for _ in range(2):
        send(method="thread/tokenUsage/updated",params=dict(threadId=token,turnId="current",tokenUsage=dict(last=counts,total=counts,modelContextWindow=11000)))
    lookup=read()
    assert lookup["method"]=="account/rateLimits/read" and lookup["params"]["threadId"]==token
    if resume:
        send(id=lookup["id"],error=dict(message="unsupported"))
    else:
        update=dict(limitId="codex",primary=dict(usedPercent=23,windowDurationMins=300))
        snapshot=dict(primary=dict(usedPercent=10),secondary=dict(usedPercent=100,windowDurationMins=10080))
        send(method="account/rateLimits/updated",params=dict(rateLimits=update))
        send(id=lookup["id"],result=dict(rateLimits=snapshot))
    if prompt.startswith("scope"):
        for i in range(2):
            send(method="item/commandExecution/requestApproval",id=i,params=dict(command="pwd",cwd=os.getcwd(),threadId=token,turnId=prompt,itemId=str(i)))
            assert read()==dict(id=i,result=dict(decision="accept"))
    if prompt=="approve":
        for i,decision in enumerate(["decline","accept"]):
            send(method="item/commandExecution/requestApproval",id=i,params=dict(command="pwd",threadId=token))
            assert read()==dict(id=i,result=dict(decision=decision))
    item=dict(id="0",type="commandExecution",command="pwd")
    send(method="item/started",params=dict(item=item))
    item["aggregatedOutput"]="ok"
    send(method="item/completed",params=dict(item=item))
    send(method="item/started",params=dict(item=dict(id="1",type="agentMessage",text="")))
    for part in ["partial", " reply"]:
        send(method="item/agentMessage/delta",params=dict(itemId="1",delta=part))
    if prompt=="wait":
        read()
    send(method="item/completed",params=dict(item=dict(id="1",type="agentMessage",text=("resumed " if resume else "")+prompt+"\n<!--atf-next:What next?-->")))
    send(method="turn/completed",params=dict(turn=dict(status="completed")))
    """#.write(to: tool, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
    let store = Store(file: file, binary: tool.path)
    await store.refreshQuota()
    #expect(store.quota?.primary?.remaining == 85)
    #expect(store.quota?.primary?.resetsAt == 1800000000)
    #expect(!store.refreshingQuota)
    #expect(store.chats.isEmpty)
    for folder in folders {
        store.create(folder.path)
        store.chats[0].draft = folder.lastPathComponent
        store.send(store.chats[0].id)
    }
    for job in Array(store.running.values) { await job.value }
    for _ in 0..<200 {
        if store.chats.allSatisfy({ $0.generatedTitle != nil }) { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(store.chats.allSatisfy { $0.title == "标题 " + $0.folder })
    #expect(store.quota?.primary?.remaining == 77)
    #expect(store.quota?.secondary?.remaining == 0)
    #expect(store.quota?.secondary?.label("") == "7 天")
    for chat in store.chats {
        #expect(chat.thread == chat.folder)
        #expect(chat.usage?.total.totalTokens == 1100)
        #expect(abs((chat.usage?.dollars ?? 0) - 0.00764) < 0.0000001)
        #expect(chat.messages.count == 3)
        #expect(chat.messages[1].tool == .command)
        #expect(chat.messages.allSatisfy { $0.timestamp != nil })
        #expect(chat.messages.last?.elapsed != nil)
        #expect(chat.messages.last?.text == chat.folder)
        #expect(chat.messages.last?.kind == .assistant)
    }
    await store.loadModels()
    #expect(store.defaultModelID == "configured")
    #expect(store.configuredEffort == "high")
    store.configuredModel = nil
    #expect(store.defaultModelID == "test")
    #expect(store.models.first?.supportedReasoningEfforts.first?.reasoningEffort == "high")
    #expect(store.models.first?.supportsFast == true)
    store.chats[0].options = Options(model: "test", effort: "high", serviceTier: "priority", automatic: false)
    store.save()
    let restored = Store(file: file, binary: tool.path)
    let id = restored.chats[0].id
    let image = Attachment(id: UUID())
    #expect(restored.chats[0].suggestion == "What next?")
    restored.chats[0].draftImages = [image]
    restored.chats[0].draft = "again"
    restored.send(id)
    #expect(restored.chats[0].suggestion == nil)
    await restored.running[id]?.value
    #expect(restored.chats[0].messages.last?.text == "resumed again")
    restored.create(folders[0].path)
    restored.chats[0].draft = "wait"
    let other = restored.chats[0].id
    restored.send(other)
    for _ in 0..<200 {
        if restored.chats[0].messages.last?.text == "partial reply" { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(restored.chats[0].messages.last?.text == "partial reply")
    #expect(restored.progress[other]?.status == "正在生成回复…")
    #expect(restored.progress[other]?.toolCount == 1)
    #expect(restored.progress[other]?.usage?.totalTokens == 1100)
    #expect(restored.progress[other]?.context == "上下文约 10%")
    restored.stop(other)
    #expect(restored.progress[other] == nil)
    #expect(restored.running[other] == nil)
    #expect(restored.chats[0].messages.last?.kind == .notice)
    #expect(restored.chats[0].messages.last?.elapsed != nil)
    restored.create(folders[0].path)
    let approvalID = restored.chats[0].id
    restored.chats[0].draft = "approve"
    restored.send(approvalID)
    for allow in [false, true] {
        for _ in 0..<200 where restored.approvals[approvalID]?.first == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let request = try #require(restored.approvals[approvalID]?.first)
        #expect(request.info.detail.contains("pwd"))
        restored.decide(approvalID, request, allow ? .once : .deny)
    }
    await restored.running[approvalID]?.value
    #expect(restored.chats[0].messages.last?.text == "approve")
    restored.chats[0].options = Options(model: "test", effort: "high", automatic: false)
    for (i, decision) in [ApprovalDecision.turn, .session, nil].enumerated() {
        restored.chats[0].draft = "scope \(i)"
        restored.send(approvalID)
        if let decision {
            for _ in 0..<200 where restored.approvals[approvalID]?.first == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            let request = try #require(restored.approvals[approvalID]?.first)
            restored.decide(approvalID, request, decision)
        }
        for _ in 0..<200 where restored.running[approvalID] != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        if restored.running[approvalID] != nil { restored.stop(approvalID) }
        #expect(restored.chats[0].messages.last?.text == "resumed scope \(i)")
        #expect(restored.hasGrants(approvalID) == (i > 0))
    }
    restored.chats[1].draft = "ok"
    restored.chats[1].options = Options(model: "test", effort: "high", automatic: false)
    restored.send(other)
    await restored.running[other]?.value
    #expect(restored.chats[1].messages.last?.kind == .assistant)
    restored.begin(in: folders[0].path)
    restored.pending.images = [image]
    restored.sendFirstMessage()
    let imageID = try #require(restored.selected)
    await restored.running[imageID]?.value
    let history = Store(file: file, binary: nil)
    #expect(history.chats[0].messages.first?.images == [image])
    #expect(history.chats[0].messages.last?.text == "image only")
    #expect(history.chats[0].draftImages == nil)
    history.chats[0].draftImages = [image]
    history.send(imageID)
    await history.running[imageID]?.value
    #expect(history.chats[0].draftImages == [image])
}

@MainActor @Test func projectsAndRecency() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "chats.json")
    let a = root.appending(path: "one/project").path, b = root.appending(path: "two/project").path
    try FileManager.default.createDirectory(atPath: a, withIntermediateDirectories: true)
    let legacy = [Chat(directory: a), Chat(directory: b), Chat(directory: a)]
    try JSONEncoder().encode(legacy).write(to: file)
    let store = Store(file: file)
    #expect(store.projects == [a, b])
    #expect(store.groupedChats[a]?.map(\.id) == [legacy[0].id, legacy[2].id])
    store.moveProjects(from: IndexSet(integer: 0), to: 2)
    store.create(a)
    #expect(store.groupedChats[a]?.first?.id == store.selected)
    store.chats[3].messages.append(Message(kind: .assistant, text: "回复"))
    #expect(store.groupedChats[a]?.first?.id == store.selected)
    store.running[legacy[2].id] = Task {}
    store.chats[3].draft = "更新"
    store.send(legacy[2].id)
    store.chats[0].messages.append(Message(kind: .assistant, text: "继续输出"))
    store.save()
    let reopened = Store(file: file)
    #expect(reopened.projects == [b, a])
    #expect(reopened.groupedChats[a]?.first?.id == legacy[2].id)
    #expect(reopened.groupedChats[b]?.count == 1)
    #expect(reopened.selected == legacy[2].id)
}

@MainActor @Test func temporaryIsolationAndRecovery() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let file = root.appending(path: "chats.json")
    let workspaces = root.appending(path: "Workspaces").path + "/"
    let store = Store(file: file)
    store.createTemporary()
    store.createTemporary()
    #expect(store.projects.isEmpty)
    let chats = try #require(store.groupedChats[nil])
    let older = try #require(chats.last)
    store.chats[1].messages.append(Message(kind: .assistant, text: "回复"))
    store.chats[1].messages[0].text.append("继续输出")
    #expect(store.groupedChats[nil]?.last?.id == older.id)
    #expect(Set(chats.map(\.directory)).count == 2)
    let first = try #require(chats.first)
    #expect(chats.allSatisfy { $0.directory.hasPrefix(workspaces) })
    store.chats[0].draft = "未发送"
    store.save()
    try fm.removeItem(atPath: first.directory)
    let restored = Store(file: file)
    #expect(restored.missingTemporary == nil)
    restored.send(first.id)
    #expect(restored.missingTemporary == first.id)
    #expect(restored.chats[0].draft == "未发送")
    restored.restoreTemporary(first.id)
    let path = restored.chats[0].directory
    #expect(path.hasPrefix(workspaces))
    #expect(path != first.directory)
    #expect(fm.fileExists(atPath: path))
    #expect(Store(file: file).chats[0].directory == path)
}

@Test func independentEditionLocks() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(Edition.directory == URL.applicationSupportDirectory.appending(path: Edition.current))
    let release = root.appending(path: "local.atfwork.mac")
    let dev = root.appending(path: Edition.developmentID)
    do {
        let first = try #require(try InstanceLock(directory: release))
        let second = try #require(try InstanceLock(directory: dev))
        try withExtendedLifetime((first, second)) { () throws -> Void in
            #expect(try InstanceLock(directory: release) == nil)
            #expect(try InstanceLock(directory: dev) == nil)
        }
    }
    #expect(try InstanceLock(directory: release) != nil)
    #expect(try InstanceLock(directory: dev) != nil)
}

@MainActor @Test func newConversationDraft() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let store = Store(file: root.appending(path: "chats.json"), binary: nil)
    store.begin()
    store.pending.text = "  "
    store.sendFirstMessage()
    #expect(store.chats.isEmpty)
    let options = Options(model: "example", effort: "high", automatic: false)
    store.pending.options = options
    store.pending.text = "第一条消息"
    store.begin(in: root.appending(path: "missing").path)
    store.sendFirstMessage()
    #expect(store.issue != nil)
    #expect(store.chats.isEmpty && store.projects.isEmpty)
    store.begin(in: root.path)
    #expect(store.selected == nil && store.chats.isEmpty)
    store.sendFirstMessage()
    let projectChat = try #require(store.chats.first)
    #expect(store.selected == projectChat.id)
    #expect(projectChat.options == options)
    #expect(projectChat.messages.first?.text == "第一条消息")
    #expect(store.projects == [root.standardizedFileURL.path])
    await store.running[projectChat.id]?.value
    store.begin(in: projectChat.directory)
    #expect(store.pending.directory == projectChat.directory)
    #expect(store.pending.text.isEmpty && store.pending.options == nil)
    store.begin()
    #expect(store.pending.directory == nil)
    store.pending.text = "临时消息"
    store.sendFirstMessage()
    let temp = try #require(store.chats.first)
    try #require(temp.isTemporary)
    defer { try? fm.removeItem(atPath: temp.directory) }
    #expect(fm.fileExists(atPath: temp.directory))
    #expect(store.projects.count == 1)
    await store.running[temp.id]?.value
}

@MainActor @Test func markdownBlocks() throws {
    let view = MarkdownView("""
    # 标题

    - **重点**
    - 第二项

    > 引用

    ```swift
    print(42)
    ```

    | A | B |
    |---|---|
    | 1 | 2 |
    """)
    #expect(view.blocks.first?.heading == 1)
    #expect(view.blocks.filter { $0.prefix == "•" }.count == 2)
    #expect(view.blocks.contains { $0.quoted })
    #expect(view.blocks.contains { $0.language == "swift" && String($0.content.characters).contains("print(42)") })
    #expect(view.blocks.filter { $0.tableID != nil }.count == 4)
}

@MainActor @Test func markdownParsesInBackground() async throws {
    let table = "| A | B |\n|---|---|\n" + (0..<20).map { "| \($0) | x |" }.joined(separator: "\n")
    let source = (0..<30).map { "段落 \($0)" }.joined(separator: "\n\n") + "\n\n" + table
    let directory = "/tmp/" + UUID().uuidString
    #expect(MarkdownView.cached(source, directory: directory) == nil)
    let document = await Task.detached { MarkdownDocument(source, directory: directory) }.value
    // A table stays in one row, and sections cover every row once.
    #expect(document.rows.count == 31)
    #expect(document.sections.flatMap { Array($0) } == Array(document.rows.indices))
    MarkdownView.store(document, for: source, directory: directory)
    #expect(MarkdownView.cached(source, directory: directory) === document)
    #expect(MarkdownView.cached(source, directory: directory + "/other") == nil)
    #expect(MarkdownView(source, directory: directory).sections == document.sections)
}

@MainActor @Test func imageClipboardAndFiles() throws {
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 16,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let data = try #require(bitmap.tiffRepresentation)
    #expect(Attachment.isImage(file: nil, types: [.tiff]))
    let png = try Attachment.png(data)
    #expect(NSBitmapImageRep(data: png)?.pixelsWide == 32)
    #expect(Attachment.isImage(file: URL(fileURLWithPath: "/tmp/截图.png"), types: [.fileURL]))
    #expect(!Attachment.isImage(file: URL(fileURLWithPath: "/tmp/a.txt"), types: [.fileURL]))
    #expect(!Attachment.isImage(file: nil, types: [.string]))
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["TEST_PASTEBOARD"] == "1"))
func macPasteboard() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.clearContents()
    let png = try Data(contentsOf: URL(fileURLWithPath: "Resources/ATFWork.icns"))
    let data = try Attachment.png(png)
    #expect(board.setData(data, forType: .png))
    let source = try #require(Attachment.sources(board).first)
    let image = try Attachment(item: source)
    defer { try? FileManager.default.removeItem(at: image.url) }
    #expect(image.thumbnail != nil)
    board.clearContents()
    #expect(board.writeObjects([image.url as NSURL]))
    #expect(Attachment.sources(board).count == 1)
}

@MainActor @Test func markdownLinksUseConversationDirectory() throws {
    let source = "[打开 Dev](./dist/ATFWork%20Dev.app) [文件](/tmp/a%20b) [网页](https://example.org/)"
    for directory in ["/tmp/项目 A", "/tmp/项目 B"] {
        let view = MarkdownView(source, directory: directory)
        let links = view.blocks.flatMap { $0.content.runs.compactMap { $0.link } }
        let app = try #require(links.first)
        #expect(app.baseURL == nil)
        #expect(app.isFileURL)
        #expect(app.path == directory + "/dist/ATFWork Dev.app")
        #expect(links.map(\.absoluteString).suffix(2) == ["file:///tmp/a%20b", "https://example.org/"])
    }
}

@MainActor @Test func standaloneAppLink() throws {
    let source = "[打开 ATFWork Dev](file:///Users/fengjianbo/Projects/ATFWork/dist/ATFWork%20Dev.app)"
    let view = MarkdownView(source, directory: "/tmp")
    let app = try #require(view.blocks.first?.standaloneFile)
    #expect(app.lastPathComponent == "ATFWork Dev.app")
    let restart = "[重新打开开发版](file:///tmp/RestartATFWorkDev.app)"
    let release = "[打开正式版](file:///tmp/ATFWork.app)"
    let buttons = MarkdownView("🟠 " + restart + "　🔵 " + release)
    let links = buttons.blocks.flatMap(\.appLinks)
    #expect(links.map(\.title) == ["重新打开开发版", "打开正式版"])
    #expect(links.map { $0.url.lastPathComponent } == ["RestartATFWorkDev.app", "ATFWork.app"])
    #expect(MarkdownView(restart).blocks.first?.appLinks.count == 1)
    #expect(MarkdownView("正文 " + restart).blocks.first?.appLinks.isEmpty == true)
    #expect(MarkdownView("正文 " + source).blocks.first?.standaloneFile == nil)
    #expect(MarkdownView("[网页](https://example.org)").blocks.first?.standaloneFile == nil)
}

@Test func toolGroupsKeepOrderAndIdentity() throws {
    let legacy = try JSONDecoder().decode(Message.self, from: Data("""
    {"id":"00000000-0000-0000-0000-000000000001","kind":"activity","text":"ls","detail":" · 退出码 0"}
    """.utf8))
    #expect(legacy.timestamp == nil)
    #expect(legacy.elapsedLabel == nil)
    let command = Message(kind: .activity, text: "pwd", tool: .command)
    let reply = Message(kind: .assistant, text: "下一步")
    let search = Message(kind: .activity, text: "搜索", tool: .search)
    let files = Message(kind: .activity, text: "文件变更", tool: .files)
    let blocks = TranscriptBlock.group([legacy, command, reply, search, files])
    #expect(blocks.map(\.id) == [legacy.id, reply.id, search.id])
    #expect(blocks.map { $0.items.count } == [2, 1, 2])
    #expect(blocks.first?.commandsOnly == true)
    #expect(blocks.last?.commandsOnly == false)
    #expect(TranscriptBlock.group([]).isEmpty)
}

@Test func turnTimeAndHistory() throws {
    let start = Date(timeIntervalSince1970: 1800000000)
    var chat = Chat(directory: "/")
    chat.messages = [
        Message(kind: .user, text: "第一轮", timestamp: start.addingTimeInterval(-60)),
        Message(kind: .user, text: "第二轮", timestamp: start),
        Message(kind: .activity, text: "pwd", timestamp: start.addingTimeInterval(2)),
        Message(kind: .assistant, text: "完成", timestamp: start.addingTimeInterval(15))
    ]
    chat.finishTurn(at: start.addingTimeInterval(16))
    let restored = try JSONDecoder().decode(Chat.self, from: JSONEncoder().encode(chat))
    #expect(restored.messages.last?.elapsedLabel == "用时 16 秒")
    #expect(restored.messages.last?.timestamp == start.addingTimeInterval(15))
    #expect(restored.messages.dropLast().allSatisfy { $0.elapsed == nil })
    chat.finishTurn(at: start.addingTimeInterval(202))
    #expect(chat.messages.last?.elapsedLabel == "用时 3 分钟 22 秒")
}

@Test func quotaResetLabels() {
    let zone = TimeZone(secondsFromGMT: 8 * 3600)!
    let now = Date(timeIntervalSince1970: 0)
    func label(_ duration: Int, _ seconds: TimeInterval?) -> String {
        Quota.Window(usedPercent: 20, windowDurationMins: duration, resetsAt: seconds)
            .resetLabel(now: now, timeZone: zone)
    }
    #expect(label(300, 12120) == "11:22（3小时22分）")
    #expect(label(300, 1) == "08:00（0小时1分）")
    #expect(label(10080, 2 * 86400 + 12120) == "01/03 周六 11:22（2天后）")
    #expect(label(10080, 16 * 3600) == "01/02 周五 00:00（1天后）")
    #expect(label(10080, 3600) == "01/01 周四 09:00（今天）")
    #expect(label(300, 0) == "08:00（已到期）")
    #expect(label(300, nil) == "暂未提供")
}

@MainActor @Test func windowDropRouting() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(file: root.appending(path: "chats.json"), binary: nil)
    let urls = [root.appending(path: "文档 1.txt"), root.appending(path: "two.pdf")]
    let providers = [
        NSItemProvider(item: urls[0] as NSURL, typeIdentifier: "public.file-url"),
        NSItemProvider(item: urls[1].dataRepresentation as NSData, typeIdentifier: "public.file-url")
    ]
    var input = await DroppedInput.read(providers)
    #expect(input.errors.isEmpty)
    #expect(input.paths == urls.map(\.path))
    store.acceptDrop(input, target: nil)
    #expect(store.pending.text == urls.map(\.path).joined(separator: "\n"))
    store.create(root.path)
    let target = store.chats[0].id
    store.chats[0].draft = "检查以下文件"
    store.create(root.path)
    let image = Attachment(id: UUID())
    input.images = [image]
    store.acceptDrop(input, target: target)
    #expect(store.chats[0].draft.isEmpty)
    #expect(store.chats[0].draftImages == nil)
    #expect(store.chats[1].draft == "检查以下文件\n" + urls.map(\.path).joined(separator: "\n"))
    #expect(store.chats[1].draftImages == [image])
    #expect(store.running.isEmpty)
}

@Test func usagePricingAcrossTurns() throws {
    func counts(_ inputs: Int) -> TokenCounts {
        TokenCounts(inputTokens: inputs, cachedInputTokens: 0, outputTokens: 0,
                    reasoningOutputTokens: 0, totalTokens: inputs, cacheWriteInputTokens: nil)
    }
    let first = TokenReport(total: counts(272000), last: counts(272000))
    let usage = SessionUsage.update(nil, report: first, model: "gpt-6.3-astra")
    #expect(usage.dollars == 2.176)
    let second = TokenReport(total: counts(282000), last: counts(10000))
    let updated = SessionUsage.update(usage, report: second, model: "gpt-6.2-sol")
    #expect(updated.dollars == 2.196)
    #expect(!updated.approximateHistory)
    #expect(SessionUsage.update(nil, report: second, model: "gpt-6.2-sol").approximateHistory)
    let long = TokenReport(total: counts(300000), last: counts(300000))
    #expect(SessionUsage.update(nil, report: long, model: "gpt-6.3-astra").dollars == 4.8)
    #expect(SessionUsage.update(nil, report: long, model: "unknown").dollars == nil)
    let chat = Chat(directory: "/", usage: updated)
    #expect(try JSONDecoder().decode(Chat.self, from: JSONEncoder().encode(chat)).usage == updated)
}

@Test func clockAndCompactUsage() {
    let utc = TimeZone(secondsFromGMT: 0)!
    #expect(LocalTime(Date(timeIntervalSince1970: 0), timeZone: utc).clock == "00:00")
    #expect(LocalTime(Date(timeIntervalSince1970: 86399), timeZone: utc).full == "1970/01/01 23:59:59")
    #expect(UsageFormat.tokens(999) == "999")
    #expect(UsageFormat.tokens(1000) == "1K")
    #expect(UsageFormat.tokens(12345) == "12.35K")
    #expect(UsageFormat.tokens(999999) == "1M")
    #expect(UsageFormat.tokens(1250000) == "1.25M")
    #expect(UsageFormat.tokens(2000000000) == "2B")
    #expect(UsageFormat.dollars(0.000023) == "≈ $0.000023")
    #expect(UsageFormat.dollars(0.36) == "≈ $0.36")
    #expect(UsageFormat.dollars(1200) == "≈ $1.2K")
    #expect(UsageFormat.dollars(nil) == "暂无定价")
}

@MainActor @Test func scopedApprovals() throws {
    let store = Store(file: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), binary: nil)
    let chat = UUID(), other = UUID()
    func request(_ app: String) throws -> Approval {
        let params: JSON = ["serverName": "apps", "threadId": "a", "turnId": UUID().uuidString,
                            "message": "Allow Computer Use to use \"\(app)\"?",
                            "_meta": ["connector_id": "computer-use", "callId": UUID().uuidString,
                                      "codex_approval_kind": "mcp_tool_call"]]
        return Approval(info: try ApprovalInfo("mcpServer/elicitation/request", params, directory: "/tmp")) { _ in }
    }
    let first = try request("ATFWork Dev")
    #expect(first.info.detail.contains("目标应用　ATFWork Dev"))
    #expect(!first.info.detail.contains("callId"))
    #expect(first.info.raw.contains("callId"))
    store.enqueue(chat, first)
    store.enqueue(chat, try request("ATFWork Dev"))
    let safari = try request("Safari")
    store.enqueue(chat, safari)
    store.decide(chat, first, .session)
    #expect(store.approvals[chat] == [safari])
    store.enqueue(chat, try request("ATFWork Dev"))
    #expect(store.approvals[chat] == [safari])
    store.enqueue(other, first)
    #expect(store.approvals[other] == [first])
    store.clearGrants(chat)
    store.enqueue(chat, first)
    #expect(store.approvals[chat] == [safari, first])
    let generic = try ApprovalInfo("mcpServer/elicitation/request", ["message": "Confirm?"], directory: "/tmp")
    #expect(generic.key == nil)
}

@Test func sharedCodexLogin() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let auth = root.appending(path: "auth.json")
    try Data("login".utf8).write(to: auth)
    let home = CodexHome(directory: root.appending(path: "private"))
    for _ in 0..<2 {
        var env = ["CODEX_HOME": root.path, "CODEX_SQLITE_HOME": root.path]
        try home.configure(&env)
        #expect(env["CODEX_HOME"] == home.directory.path)
        #expect(env["CODEX_SQLITE_HOME"] == home.directory.path)
    }
    #expect(try fm.destinationOfSymbolicLink(atPath: home.directory.appending(path: "auth.json").path)
            == auth.path)
}

@MainActor @Test func archiveAndFilterConversations() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "chats.json")
    let store = Store(file: file, binary: nil)
    let start = Calendar.current.startOfDay(for: Date())
    let cutoff = try #require(Calendar.current.date(byAdding: .day, value: -6, to: start))
    let old = Chat(directory: "/tmp/old", temporary: true, updatedAt: cutoff.addingTimeInterval(-1))
    let project = Chat(directory: "/project", updatedAt: cutoff)
    store.create(project.directory)
    store.chats = [old, project]
    store.selected = old.id
    store.filters.temporary.days = 7
    store.filters.projects.days = 7
    #expect(store.selected == project.id)
    #expect(store.groupedChats[nil] == nil)
    #expect(store.groupedChats[project.directory]?.first?.id == project.id)
    store.setArchived(true, for: project.id)
    #expect(store.groupedChats.isEmpty)
    #expect(store.selected == nil)
    store.filters.projects.includeArchived = true
    let reopened = Store(file: file, binary: nil)
    #expect(reopened.filters == store.filters)
    #expect(reopened.selected == project.id)
    #expect(reopened.chats.last?.archived == true)
    reopened.setArchived(false, for: project.id)
    reopened.filters.temporary = ChatFilter()
    #expect(reopened.filters.projects.days == 7)
    #expect(reopened.filters.projects.includeArchived)
    #expect(reopened.groupedChats.count == 2)
    reopened.deleteChat(project.id)
    #expect(reopened.selected == old.id)
    #expect(Store(file: file, binary: nil).chats.map(\.id) == [old.id])
}

@MainActor @Test func protectRunningAndUnsavedChats() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(file: root.appending(path: "chats.json"), binary: nil)
    let chat = Chat(directory: "/project", archived: true)
    store.chats = [chat]
    store.running[chat.id] = Task {}
    store.deleteChat(chat.id)
    store.setArchived(false, for: chat.id)
    #expect(store.groupedChats[chat.directory]?.first?.archived == true)
    store.running[chat.id] = nil
    try Data().write(to: root)
    store.deleteChat(chat.id)
    #expect(store.issue != nil)
    #expect(store.chats.first?.id == chat.id)
}

@MainActor @Test func independentSidebarFilters() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "chats.json")
    let previous = #"{"filter":{"includeArchived":true,"days":30},"chats":[],"projects":["/project"]}"#
    try Data(previous.utf8).write(to: file)
    let store = Store(file: file, binary: nil)
    #expect(store.filters.temporary == ChatFilter(includeArchived: true, days: 30))
    #expect(store.filters.projects == store.filters.temporary)
    let date = try #require(Calendar.current.date(byAdding: .day, value: -10, to: Date()))
    let temp = Chat(directory: "/tmp", archived: true, temporary: true, updatedAt: date)
    let project = Chat(directory: "/project", archived: true, updatedAt: date)
    store.chats = [temp, project]
    store.filters.temporary.days = 7
    #expect(store.groupedChats[nil] == nil)
    #expect(store.groupedChats[project.directory]?.first?.id == project.id)
    store.filters.projects = ChatFilter()
    store.filters.temporary.days = 90
    let restored = Store(file: file, binary: nil)
    #expect(restored.groupedChats[nil]?.first?.id == temp.id)
    #expect(restored.groupedChats[project.directory] == nil)
    #expect(restored.filters == store.filters)
}

@Test func turnProgressReplayAndParallelTools() {
    func counts(_ n: Int) -> TokenCounts {
        TokenCounts(inputTokens: 80*n, cachedInputTokens: 30*n, outputTokens: 20*n,
                    reasoningOutputTokens: 5*n, totalTokens: 100*n, cacheWriteInputTokens: 0)
    }
    var progress = TurnProgress(baseline: counts(1))
    progress.update(TokenReport(total: counts(4), last: counts(1)), replay: true)
    #expect(progress.usage == nil)
    #expect(progress.context == nil)
    for n in [5, 6, 6, 5] {
        progress.update(TokenReport(total: counts(n), last: counts(1), modelContextWindow: 500), replay: false)
    }
    #expect(progress.usage == counts(2))
    #expect(progress.context == "上下文约 20%")
    progress.change("a", label: "搜索", tool: true)
    progress.change("b", label: "命令", tool: true)
    progress.change("review", label: "审批", tool: false)
    progress.change("b", label: nil, tool: true)
    #expect(progress.status == "审批")
    progress.change("review", label: nil, tool: false)
    #expect(progress.status == "搜索")
    #expect(progress.toolCount == 2)
}

@Test func followUpStreamingAndExtraction() {
    var reply = Message(kind: .assistant, text: "正文\n")
    for character in "<!--atf-next:能举个例子吗？-->" {
        reply.text.append(character)
        #expect(reply.replyText == "正文")
    }
    #expect(reply.extractSuggestion() == "能举个例子吗？")
    #expect(reply.text == "正文")

    let code = "示例\n```html\n<!--atf-next:example-->\n```"
    var normal = Message(kind: .assistant, text: code)
    #expect(normal.extractSuggestion() == nil)
    #expect(normal.text == code)
}

@MainActor @Test func tabAcceptsSuggestionWithoutSending() {
    let editor = Composer.Editor(frame: NSRect(x: 0, y: 0, width: 400, height: 80))
    var draft = ""
    var hint: String? = "下一步怎么做？"
    var sent = false
    editor.parent = Composer(text: .init(get: { draft }, set: { draft = $0 }),
                             images: .constant(nil), error: .constant(nil),
                             suggestion: .init(get: { hint }, set: { hint = $0 })) { sent = true }
    editor.cancelOperation(nil)
    #expect(hint == nil)
    #expect(draft.isEmpty)
    hint = "能举个例子吗？"
    editor.insertTab(nil)
    #expect(draft == hint)
    #expect(editor.selectedRange().location == draft.utf16.count)
    #expect(!sent)
    editor.insertTab(nil)
    #expect(draft == "能举个例子吗？\t")
}

@MainActor @Test func chatTitlesSurviveReloadAndPreferManualChanges() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "chats.json")
    let store = Store(file: file, binary: nil)
    let first = Chat(directory: "/project")
    let second = Chat(directory: "/project")
    store.chats = [first, second]
    store.applyGeneratedTitle("自动标题", to: first.id)
    store.renameChat(first.id, to: "  ")
    store.renameChat(second.id, to: " 手动标题 ")
    store.applyGeneratedTitle("迟到的标题", to: second.id)
    let restored = Store(file: file, binary: nil)
    #expect(restored.chats.map(\.title) == ["自动标题", "手动标题"])
    restored.renameChat(first.id, to: "替换自动标题")
    #expect(Store(file: file, binary: nil).chats.first?.title == "替换自动标题")
}

@MainActor @Test func speedTracksModelSupportAndExplicitStandard() throws {
    let store = Store(file: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), binary: nil)
    var model = ModelOption(model: "test", displayName: "Test", defaultReasoningEffort: "high",
                            supportedReasoningEfforts: [], isDefault: true)
    model.additionalSpeedTiers = ["fast"]
    model.defaultServiceTier = "priority"
    store.models = [model]
    let legacy = try JSONDecoder().decode(Options.self, from: Data(#"{"automatic":true}"#.utf8))
    #expect(store.speedTier(for: legacy) == "priority")
    #expect(store.speedTier(for: Options(serviceTier: "default")) == "default")
    model.serviceTiers = []
    store.models = [model]
    #expect(store.speedTier(for: Options(serviceTier: "priority")) == "default")
}

@MainActor @Test func pinnedChatsStayInTheirGroups() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "chats.json")
    let store = Store(file: file, binary: nil)
    let old = Chat(directory: "/project", updatedAt: .distantPast)
    let recent = Chat(directory: "/project", updatedAt: Date())
    let temporary = Chat(directory: "/tmp/old", temporary: true, updatedAt: .distantPast)
    let other = Chat(directory: "/tmp/new", temporary: true, updatedAt: Date())
    store.create(old.directory)
    store.chats = [recent, old, other, temporary]
    store.setPinned(true, for: recent.id)
    store.setPinned(true, for: old.id)
    store.setPinned(true, for: temporary.id)
    store.chats[0].lastInteractionAt = Date()
    store.filters.temporary.days = 7
    store.save()
    let reopened = Store(file: file, binary: nil)
    #expect(reopened.groupedChats[old.directory]?.first?.id == old.id)
    #expect(reopened.groupedChats[nil]?.first?.id == temporary.id)
    reopened.setPinned(false, for: old.id)
    #expect(reopened.groupedChats[old.directory]?.first?.id == recent.id)
    reopened.setPinned(false, for: temporary.id)
    #expect(reopened.groupedChats[nil]?.map(\.id) == [other.id])
    reopened.setArchived(true, for: recent.id)
    #expect(reopened.chats.first?.pinnedAt == nil)
}

@MainActor @Test func projectLifecyclePreservesFilesAndUnsentMessages() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let file = root.appending(path: "chats.json")
    let original = root.appending(path: "original")
    let moved = root.appending(path: "moved")
    try fm.createDirectory(at: original, withIntermediateDirectories: true)
    let store = Store(file: file, binary: nil)
    store.create(original.path, worktree: root.path)
    store.chats[0].archived = true
    store.create(original.path, text: "草稿")
    let id = try #require(store.selected)
    store.chats[0].queued = [Message(kind: .user, text: "排队")]
    store.running[id] = Task {}
    store.removeProject(original.path, deleteRecords: true)
    #expect(store.projects == [original.path])
    store.running[id] = nil
    store.removeProject(original.path, deleteRecords: false)
    let restored = Store(file: file, binary: nil)
    #expect(restored.selected == nil)
    #expect(restored.groupedChats.isEmpty)
    restored.begin(in: original.path)
    #expect(restored.groupedChats[original.path]?.first?.id == id)
    try fm.moveItem(at: original, to: moved)
    restored.send(id)
    restored.resumeQueue(id)
    #expect(restored.chats[0].draft == "草稿")
    #expect(restored.chats[0].queued?.first?.text == "排队")
    #expect(restored.chats[0].messages.isEmpty)
    restored.relocateProject(original.path, to: moved.path)
    #expect(restored.pending.directory == moved.path)
    #expect(restored.chats[0].directory == moved.path)
    #expect(restored.chats[1].worktreeSource == moved.path)
    #expect(restored.chats[1].directory == root.path)
    restored.removeProject(moved.path, deleteRecords: true)
    let deleted = Store(file: file, binary: nil)
    #expect(deleted.chats.isEmpty)
    #expect(deleted.projects.isEmpty)
    #expect(fm.fileExists(atPath: moved.path))
}
