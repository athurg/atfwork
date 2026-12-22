import SwiftUI
import WebKit

struct MermaidBlock: View {
    let code: String
    @Environment(\.colorScheme) private var scheme
    @State private var showSource = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Mermaid").foregroundStyle(.secondary)
                Spacer()
                Button(showSource ? "图表" : "源码") { showSource.toggle() }
                    .buttonStyle(.link)
                CopyButton(text: code)
            }
            if showSource {
                DiagramSource(code: code)
            } else {
                DiagramPreview(code: code, dark: scheme == .dark)
                    .id([code, scheme == .dark ? "dark" : "light"])
            }
        }
        .padding(12).background(.quinary, in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct DiagramSource: View {
    let code: String
    var body: some View {
        ScrollView(.horizontal) {
            Text(verbatim: code).font(.system(.body, design: .monospaced))
        }
    }
}

private struct DiagramPreview: View {
    let code: String
    let dark: Bool
    @State private var image: NSImage?
    @State private var height: CGFloat?
    @State private var active = false
    // Each web view loads its own copy of Mermaid, so start them one at a time.
    @Observable final class Queue {
        var ids: [UUID] = []
    }
    private static let queue = Queue()
    @State private var id = UUID()
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    init(code: String, dark: Bool) {
        self.code = code
        self.dark = dark
        _image = State(initialValue: Self.cache.object(forKey: Self.key(code, dark)))
    }

    private static func key(_ code: String, _ dark: Bool) -> NSString {
        ((dark ? "dark:" : "light:") + code) as NSString
    }

    private func release() {
        Self.queue.ids.removeAll { $0 == id }
    }

    var body: some View {
        if let image {
            let diagram = Image(nsImage: image).resizable().scaledToFit().accessibilityLabel(code)
            if image.size.height > 560 {
                ScrollView(.vertical) { diagram }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: 560)
            } else {
                diagram
            }
        } else if height == 0 {
            Text("图表渲染失败，请检查 Mermaid 语法。").foregroundStyle(.secondary)
            DiagramSource(code: code)
        } else {
            ZStack {
                Color.clear
                if active {
                    DiagramView(code: code, dark: dark, height: $height) { snapshot in
                        Self.cache.setObject(snapshot, forKey: Self.key(code, dark),
                                             cost: Int(snapshot.size.width * snapshot.size.height * 16))
                        image = snapshot
                    }
                }
            }
            .frame(height: (height ?? 0) > 2400 ? 560 : height ?? 48)
            .frame(height: min(height ?? 48, 560), alignment: .top)
            .clipped()
            .overlay {
                if height == nil { ProgressView().controlSize(.small) }
            }
            .onAppear {
                if height == nil && !Self.queue.ids.contains(id) { Self.queue.ids.append(id) }
            }
            .onDisappear {
                release()
                if height == nil { active = false }
            }
            .onChange(of: height) { if height != nil { release() } }
            .task(id: Self.queue.ids.first == id) {
                guard Self.queue.ids.first == id else { return }
                if let hit = Self.cache.object(forKey: Self.key(code, dark)) {
                    image = hit
                    release()
                    return
                }
                active = true
                // A stalled web view must not block the queue.
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { release() }
            }
        }
    }
}

private struct DiagramView: NSViewRepresentable {
    let code: String
    let dark: Bool
    @Binding var height: CGFloat?
    let onSnapshot: (NSImage) -> Void

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "size")
        web.navigationDelegate = nil
        web.stopLoading()
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "size")
        let web = SnapshotWebView(frame: .zero, configuration: config)
        web.onLayout = { [weak coordinator = context.coordinator] web in
            coordinator?.capture(web)
        }
        web.navigationDelegate = context.coordinator
        web.setValue(false, forKey: "drawsBackground")
        if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Mermaid") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            DispatchQueue.main.async { height = 0 }
        }
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.view.code != code else { return }
        coordinator.view = self
        coordinator.render(web)
    }

    private final class SnapshotWebView: WKWebView {
        var onLayout: ((WKWebView) -> Void)?

        override func layout() {
            super.layout()
            onLayout?(self)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var view: DiagramView
        private var capturing = false
        private var ready = false
        private var revision = 0

        init(_ view: DiagramView) { self.view = view }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            render(webView)
        }

        func render(_ web: WKWebView) {
            guard ready else { return }
            revision += 1
            let current = revision
            web.callAsyncJavaScript("""
                window.revision = revision;
                window.observer?.disconnect();
                mermaid.initialize({startOnLoad:false, securityLevel:'strict',
                    suppressErrorRendering:true, theme:dark?'dark':'default'});
                const {svg} = await mermaid.render('diagram' + revision, code);
                if (window.revision !== revision) return;
                document.body.innerHTML = svg;
                const graph = document.querySelector('svg');
                window.observer = new ResizeObserver(() => {
                    window.webkit.messageHandlers.size.postMessage(
                        [revision, Math.ceil(graph.getBoundingClientRect().height)]);
                });
                window.observer.observe(graph);
                """, arguments: ["code": view.code, "dark": view.dark, "revision": current],
                in: nil, in: .page) { [weak self] result in
                    guard let self, revision == current else { return }
                    if case .failure = result { view.height = 0 }
                }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let size = message.body as? [Int], size.count == 2, size[0] == revision else { return }
            let height = CGFloat(size[1])
            view.height = height
            if let web = message.webView { web.needsLayout = true }
        }

        func capture(_ web: WKWebView) {
            // Keep oversized diagrams live and scrollable rather than allocating a huge bitmap.
            guard !capturing, let height = view.height, height > 0, height <= 2400,
                  web.bounds.height >= height,
                  web.bounds.width > 0 else { return }
            capturing = true
            let config = WKSnapshotConfiguration()
            config.rect = CGRect(x: 0, y: 0, width: web.bounds.width, height: height)
            let current = revision
            web.takeSnapshot(with: config) { [weak self] image, _ in
                guard let self, revision == current else { return }
                capturing = false
                if let image, view.height == height { view.onSnapshot(image) }
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { view.height = 0 }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            view.height = 0
        }
    }
}
