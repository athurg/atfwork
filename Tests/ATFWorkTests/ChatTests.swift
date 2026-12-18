import Testing
import Foundation
@testable import ATFWork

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
    assert sys.argv[1:]==["app-server"]
    assert read()["method"]=="initialize"
    send(id=1,result={})
    assert read()["method"]=="initialized"
    r=read()
    if r["method"]=="model/list":
        send(id=2,result={"data":[dict(model="test",displayName="Test",isDefault=True,defaultReasoningEffort="low",supportedReasoningEfforts=[dict(reasoningEffort="high")])]})
        sys.exit()
    token=os.path.basename(os.getcwd())
    resume=r["method"]=="thread/resume"
    a=r["params"]
    assert a["sandbox"]=="workspace-write" and os.path.samefile(a["cwd"],os.getcwd())
    assert a["approvalPolicy"]=="on-request"
    if resume:
        assert a["threadId"]==token and a["approvalsReviewer"]=="auto_review" and a["model"]=="test"
    else:
        assert a["approvalsReviewer"]=="user"
    send(id=3,result=dict(thread=dict(id=token)))
    turn=read()
    b=turn["params"]
    assert turn["method"]=="turn/start" and b["threadId"]==token
    assert b["approvalsReviewer"]==a["approvalsReviewer"]
    if resume: assert b["effort"]=="high" and b["model"]=="test"
    prompt=b["input"][0]["text"]
    send(id=4,result={})
    if prompt=="wait":
        read()
    if prompt=="approve":
        for i,decision in enumerate(["decline","accept"]):
            send(method="item/commandExecution/requestApproval",id=i,params=dict(command="pwd",threadId=token))
            assert read()==dict(id=i,result=dict(decision=decision))
    item=dict(id="0",type="commandExecution",command="pwd")
    send(method="item/started",params=dict(item=item))
    item["aggregatedOutput"]="ok"
    send(method="item/completed",params=dict(item=item))
    send(method="item/completed",params=dict(item=dict(id="1",type="agentMessage",text=("resumed " if resume else "")+prompt)))
    send(method="turn/completed",params=dict(turn=dict(status="completed")))
    """#.write(to: tool, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
    let store = Store(file: file, binary: tool.path)
    for folder in folders {
        store.create(folder.path)
        store.chats[0].draft = folder.lastPathComponent
        store.send(store.chats[0].id)
    }
    for job in Array(store.running.values) { await job.value }
    for chat in store.chats {
        #expect(chat.thread == chat.folder)
        #expect(chat.messages.count == 3)
        #expect(chat.messages.last?.text == chat.folder)
        #expect(chat.messages.last?.kind == .assistant)
    }
    await store.loadModels()
    #expect(store.models.first?.supportedReasoningEfforts.first?.reasoningEffort == "high")
    store.chats[0].options = Options(model: "test", effort: "high", automatic: true)
    store.save()
    let restored = Store(file: file, binary: tool.path)
    let id = restored.chats[0].id
    restored.chats[0].draft = "again"
    restored.send(id)
    await restored.running[id]?.value
    #expect(restored.chats[0].messages.last?.text == "resumed again")
    restored.create(folders[0].path)
    restored.chats[0].draft = "wait"
    let other = restored.chats[0].id
    restored.send(other)
    try await Task.sleep(for: .milliseconds(120))
    restored.stop(other)
    #expect(restored.running[other] == nil)
    #expect(restored.chats[0].messages.last?.kind == .notice)
    restored.create(folders[0].path)
    let approvalID = restored.chats[0].id
    restored.chats[0].draft = "approve"
    restored.send(approvalID)
    for allow in [false, true] {
        for _ in 0..<200 where restored.approvals[approvalID]?.first == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let request = try #require(restored.approvals[approvalID]?.first)
        #expect(request.detail.contains("pwd"))
        restored.decide(approvalID, request, allow: allow)
    }
    await restored.running[approvalID]?.value
    #expect(restored.chats[0].messages.last?.text == "approve")
    restored.chats[1].draft = "ok"
    restored.chats[1].options = Options(model: "test", effort: "high", automatic: true)
    restored.send(other)
    await restored.running[other]?.value
    #expect(restored.chats[1].messages.last?.kind == .assistant)
}
