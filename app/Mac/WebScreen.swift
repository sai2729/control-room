import SwiftUI
import WebKit

/// A native window showing one view of the dashboard (a screen, the terminal or the stats).
struct WebScreen: View {
    @Environment(Monitor.self) private var monitor
    let view: String
    @State private var reloadToken = 0

    var body: some View {
        WebView(url: url, reloadToken: reloadToken)
            .navigationTitle(title)
            .toolbar {
                ToolbarItemGroup {
                    Button { reloadToken += 1 } label: { Label("Reconnect", systemImage: "arrow.clockwise") }
                        .help("Reload this view")
                    Button { Actions.openInBrowser(view, base: monitor.baseURL) } label: { Label("Open in Browser", systemImage: "safari") }
                        .help("Open in your browser")
                }
            }
            .frame(minWidth: 640, minHeight: 420)
    }

    private var url: URL {
        StatsClient.url(base: monitor.baseURL, path: "/?v=\(view)")
            ?? URL(string: "about:blank")!
    }

    private var title: String {
        let what = view == "term" ? "Terminal" : view == "stats" ? "Stats" : monitor.stats?.vnc?[view] ?? "Screen"
        return "\(monitor.stats?.host ?? "Control Room") · \(what)"
    }
}

struct WebView: NSViewRepresentable {
    let url: URL
    let reloadToken: Int

    final class Coordinator: NSObject, WKUIDelegate {
        var token = 0
        var url: URL?
        // links that open a new window go to the default browser
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let u = navigationAction.request.url { NSWorkspace.shared.open(u) }
            return nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()   // keeps the page's view choices between launches
        cfg.preferences.isElementFullscreenEnabled = true
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.uiDelegate = context.coordinator
        wv.allowsMagnification = true
        wv.setValue(false, forKey: "drawsBackground")
        context.coordinator.token = reloadToken
        context.coordinator.url = url
        wv.load(URLRequest(url: url))
        return wv
    }

    func updateNSView(_ wv: WKWebView, context: Context) {
        if context.coordinator.token != reloadToken || context.coordinator.url != url {
            context.coordinator.token = reloadToken
            context.coordinator.url = url
            wv.load(URLRequest(url: url))
        }
    }
}
