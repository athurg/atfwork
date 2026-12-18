import Testing
import SwiftUI
@testable import ATFWork

@MainActor @Test func sidebarStopsAtMinimumWidth() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Store(file: root.appending(path: "chats.json"))
    let window = NSWindow(contentViewController: NSHostingController(rootView: Workspace(store: store)))
    window.setContentSize(NSSize(width: 1060, height: 740))
    window.contentView?.layoutSubtreeIfNeeded()
    await Task.yield()

    func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let split = view as? T { return split }
        for child in view.subviews {
            if let split = find(type, in: child) { return split }
        }
        return nil
    }
    let content = try #require(window.contentView)
    let split = try #require(find(NSSplitView.self, in: content))
    let controller = try #require(split.delegate as? NSSplitViewController)
    let sidebar = try #require(controller.splitViewItems.first)
    #expect(sidebar.canCollapse == false)
    #expect(sidebar.minimumThickness == 260)
    let anchor = try #require(find(SidebarResizePolicy.Anchor.self, in: content))
    func mouse(_ type: NSEvent.EventType, x: CGFloat) throws {
        let point = split.convert(NSPoint(x: x, y: split.bounds.midY), to: nil)
        try #require(anchor.handle(type, at: point))
        split.layoutSubtreeIfNeeded()
    }

    try mouse(.leftMouseDown, x: split.arrangedSubviews[0].frame.maxX)
    for (x, expected) in [(320, 320), (250, 260), (10, 260), (290, 290), (400, 360), (5, 260)] {
        try mouse(.leftMouseDragged, x: CGFloat(x))
        #expect(split.arrangedSubviews[0].frame.width == CGFloat(expected))
        #expect(!sidebar.isCollapsed)
    }
    try mouse(.leftMouseUp, x: 5)
    #expect(!sidebar.isCollapsed)

    let controls = try #require(find(TitlebarControls.Anchor.self, in: content))
    let buttons = controls.accessory.view
    let close = try #require(window.standardWindowButton(.closeButton))
    for width: CGFloat in [260, 360] {
        split.setPosition(width, ofDividerAt: 0)
        content.layoutSubtreeIfNeeded()
        await Task.yield()
        let center = close.convert(close.bounds, to: nil).midY
        let buttonCenter = buttons.convert(buttons.bounds, to: nil).midY
        #expect(abs(buttonCenter - center) <= 1)
        #expect(buttons.convert(buttons.bounds, to: nil).maxX == width - 10)
    }
}
