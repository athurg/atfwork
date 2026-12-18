import Testing
import Foundation
@testable import ATFWork

@Test func events() {
    #expect(Event.parse(Data(#"{"type":"turn.failed","error":{"message":"offline"}}"#.utf8)) == .failure("offline"))
    #expect(Event.parse(Data(#"{"type":"item.completed","item":{"type":"agent_message","text":"好","id":"1"}}"#.utf8)) == .reply("1","好"))
    #expect(Event.parse(Data("garbage".utf8)) == nil)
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
    #!/bin/zsh
    set -eu
    [[ "$1" == exec && "$2" == --json && "$5" == workspace-write && "$7" -ef "$PWD" ]] || exit 2
    prompt=$(cat)
    token="${PWD:t}"
    if [[ "$8" == resume ]]; then
      [[ "$9" == "$token" && "${10}" == - ]] || exit 3
      prompt="resumed $prompt"
    else
      [[ "$8" == - ]] || exit 4
    fi
    printf '{"type":"thread.started","thread_id":"%s"}\n' "$token"
    if [[ "$prompt" == wait ]]; then exec sleep 5; fi
    echo '{"type":"item.started","item":{"id":"0","type":"command_execution","command":"pwd"}}'
    echo '{"type":"item.completed","item":{"id":"0","type":"command_execution","command":"pwd","aggregated_output":"ok"}}'
    printf '{"type":"item.completed","item":{"id":"1","type":"agent_message","text":"%s"}}\n' "$prompt"
    printf '{"type":"turn.completed"}'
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
    restored.chats[0].draft = "ok"
    restored.send(other)
    await restored.running[other]?.value
    #expect(restored.chats[0].messages.last?.kind == .assistant)
}
