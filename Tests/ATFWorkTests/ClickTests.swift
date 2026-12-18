import Testing
import SwiftUI
@testable import ATFWork

@MainActor @Test func sidebarDisclosureAndArchiveClicks() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(file: root.appending(path: "chats.json"), binary: nil)
    store.create("/tmp/ATFWork")
    store.chats[0].messages.append(Message(kind: .user, text: "项目会话测试"))
    store.chats.append(Chat(directory: "/tmp", temporary: true, updatedAt: Date(),
                            messages: [Message(kind: .user, text: "独立会话测试")]))
    let window = NSWindow(contentViewController: NSHostingController(rootView: Workspace(store: store)))
    window.setContentSize(NSSize(width: 900, height: 510))
    window.orderBack(nil)
    defer { window.orderOut(nil) }
    let view = try #require(window.contentView)
    func find(_ v: NSView) -> NSTableView? {
        if let t = v as? NSTableView { return t }
        for child in v.subviews { if let match = find(child) { return match } }
        return nil
    }
    try await Task.sleep(for: .milliseconds(300))
    let table = try #require(find(view))
    func click(_ row: Int, trailing: Bool = false) async throws {
        let cell = try #require(table.view(atColumn: 0, row: row, makeIfNecessary: true))
        let x = trailing ? cell.frame.maxX - 12 : cell.frame.minX + 8
        let point = table.convert(NSPoint(x: x, y: table.rect(ofRow: row).midY), to: nil)
        for type in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        try await Task.sleep(for: .milliseconds(250))
    }

    try #require(table.numberOfRows == 5)
    store.selected = store.chats[1].id
    try await Task.sleep(for: .milliseconds(250))
    #expect(table.selectedRow == 1)
    #expect(table.selectionHighlightStyle == .none)
    store.selected = store.chats[0].id
    try await Task.sleep(for: .milliseconds(250))
    #expect(table.selectedRow == 4)
    for (row, count) in [(0, 4), (2, 3), (3, 4)] {
        try await click(row)
        try #require(table.numberOfRows == count)
        try await click(row)
        try #require(table.numberOfRows == 5)
    }
    try await click(1, trailing: true)
    try #require(store.chats[1].archived == true)
    #expect(table.numberOfRows == 4)
    store.filters.temporary.includeArchived = true
    try await Task.sleep(for: .milliseconds(250))
    try await click(1, trailing: true)
    #expect(store.chats[1].archived == false)
    #expect(store.selected == store.chats[0].id)
}
