import SwiftUI

// A leading titlebar accessory stays next to the window controls even when
// the sidebar is collapsed. Navigation toolbar items belong to the detail pane.
struct TitlebarControls: NSViewRepresentable {
    @Binding var columns: NavigationSplitViewVisibility
    let store: Store

    private struct Buttons: View {
        @Binding var columns: NavigationSplitViewVisibility
        let store: Store

        var body: some View {
            HStack(spacing: 3) {
                Button {
                    withAnimation { columns = columns == .detailOnly ? .all : .detailOnly }
                } label: {
                    Image(systemName: "sidebar.left").frame(width: 25, height: 25)
                }
                .help(columns == .detailOnly ? "显示侧栏" : "隐藏侧栏")
                .accessibilityLabel(columns == .detailOnly ? "显示侧栏" : "隐藏侧栏")
                .hoverBackground(0)
                Button { store.begin() } label: {
                    Image(systemName: "square.and.pencil").frame(width: 25, height: 25)
                }
                .help("新建会话 (⌘N)")
                .accessibilityLabel("新建会话")
                .hoverBackground(0)
            }
            .font(.system(size: 14, weight: .medium))
            .buttonStyle(.plain)
            .frame(width: 65)
        }
    }

    final class Anchor: NSView {
        let accessory = NSTitlebarAccessoryViewController()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.titlebarSeparatorStyle = .none
            window.addTitlebarAccessoryViewController(accessory)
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
        host.frame.size = NSSize(width: 65, height: 28)
        anchor.accessory.layoutAttribute = .left
        anchor.accessory.view = host
        return anchor
    }

    func updateNSView(_ anchor: Anchor, context: Context) {
        (anchor.accessory.view as? NSHostingView<Buttons>)?.rootView = Buttons(columns: $columns, store: store)
    }
}
