import SwiftUI

// A leading titlebar accessory stays next to the window controls even when
// the sidebar is collapsed. Navigation toolbar items belong to the detail pane.
struct TitlebarControls: NSViewRepresentable {
    @Binding var columns: NavigationSplitViewVisibility
    let store: Store
    let sidebarWidth: CGFloat

    private struct Buttons: View {
        @Binding var columns: NavigationSplitViewVisibility
        let store: Store

        var body: some View {
            HStack(spacing: 0) {
                Button {
                    withAnimation { columns = columns == .detailOnly ? .all : .detailOnly }
                } label: {
                    Image(systemName: "sidebar.left").frame(width: 25, height: 25)
                }
                .help(columns == .detailOnly ? "显示侧栏" : "隐藏侧栏")
                .accessibilityLabel(columns == .detailOnly ? "显示侧栏" : "隐藏侧栏")
                .hoverBackground(0)
                Spacer(minLength: 0)
                Button { store.begin() } label: {
                    Image(systemName: "square.and.pencil").frame(width: 25, height: 25)
                }
                .help("新建会话 (⌘N)")
                .accessibilityLabel("新建会话")
                .hoverBackground(0)
            }
            .font(.system(size: 14, weight: .medium))
            .buttonStyle(.plain)
            .padding(.horizontal, 6)
        }
    }

    final class Anchor: NSView {
        let accessory = NSTitlebarAccessoryViewController()
        var trailingEdge: CGFloat? { didSet { resizeAccessory() } }

        func resizeAccessory() {
            let view = accessory.view
            guard view.window != nil, let container = view.superview else { return }
            let left = view.convert(.zero as NSPoint, to: nil).x
            let width = trailingEdge.map { max(65, $0 - left - 10) } ?? 65
            // Keep the SwiftUI buttons centered as AppKit changes the toolbar height.
            let size = NSSize(width: width, height: container.bounds.height)
            if view.frame.size != size { view.setFrameSize(size) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.titlebarSeparatorStyle = .none
            window.addTitlebarAccessoryViewController(accessory)
            resizeAccessory()
            DispatchQueue.main.async { [weak self] in self?.resizeAccessory() }
        }

        override func viewWillMove(toWindow next: NSWindow?) {
            if let window, window !== next,
               let index = window.titlebarAccessoryViewControllers.firstIndex(of: accessory) {
                window.removeTitlebarAccessoryViewController(at: index)
                window.titlebarSeparatorStyle = .automatic
            }
            super.viewWillMove(toWindow: next)
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        let host = NSHostingView(rootView: Buttons(columns: $columns, store: store))
        host.sizingOptions = []
        host.autoresizingMask = [.height]
        host.frame.size = NSSize(width: 65, height: 28)
        anchor.accessory.layoutAttribute = .left
        anchor.accessory.view = host
        return anchor
    }

    func updateNSView(_ anchor: Anchor, context: Context) {
        anchor.trailingEdge = columns == .detailOnly ? nil : sidebarWidth
        (anchor.accessory.view as? NSHostingView<Buttons>)?.rootView = Buttons(columns: $columns, store: store)
    }
}
