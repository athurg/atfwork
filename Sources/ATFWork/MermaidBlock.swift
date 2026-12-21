import SwiftUI
import WebKit

struct MermaidBlock: View {
    let code: String
    @Environment(\.colorScheme) private var scheme
    @State private var showSource = false
    @State private var height: CGFloat?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Mermaid").foregroundStyle(.secondary)
                Spacer()
                Button(showSource ? "图表" : "源码") { showSource.toggle() }
                    .buttonStyle(.link)
                CopyButton(text: code)
            }
            if !showSource {
                DiagramView(code: code, dark: scheme == .dark, height: $height)
                    .id(scheme)
                    .frame(height: min(height ?? 48, 560))
                    .overlay {
                        if height == nil { ProgressView().controlSize(.small) }
                    }
                if height == 0 {
                    Text("图表渲染失败，请检查 Mermaid 语法。").foregroundStyle(.secondary)
                }
            }
            if showSource || height == 0 {
                ScrollView(.horizontal) {
                    Text(verbatim: code).font(.system(.body, design: .monospaced))
                }
            }
        }
        .padding(12).background(.quinary, in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct DiagramView: NSViewRepresentable {
    let code: String
    let dark: Bool
    @Binding var height: CGFloat?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "size")
        let web = WKWebView(frame: .zero, configuration: config)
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

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var view: DiagramView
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
            view.height = CGFloat(size[1])
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { view.height = 0 }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            view.height = 0
        }
    }
}
