import SwiftUI
import WebKit

/// Keeps one live web view per screen, so switching tabs or rotating doesn't drop the connection.
@MainActor
@Observable
final class WebSessions {
    @ObservationIgnored private var all: [String: WebSession] = [:]
    func session(_ s: Screen, on d: Device) -> WebSession {
        let key = "\(d.id) \(d.baseURL)/\(s.rawValue)"
        if let w = all[key] { return w }
        let w = WebSession(screen: s, device: d)
        all[key] = w
        return w
    }

    /// Closes the screens of computers that were removed.
    func keep(_ devices: [Device]) {
        all = all.filter { k, _ in devices.contains { k.hasPrefix("\($0.id) \($0.baseURL)/") } }
    }
}

@MainActor
@Observable
final class WebSession: NSObject, WKNavigationDelegate, WKUIDelegate {
    enum Phase: Equatable { case loading, ready, failed(String) }
    private(set) var phase = Phase.loading
    private(set) var zoomed = false
    /// The remote screen is connected and signed in, so gestures and keys reach it.
    private(set) var connected = false
    let keys: RemoteKeys
    @ObservationIgnored private var touch = ("trackpad", 1.0, 1.0)
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private let url: URL

    init(screen: Screen, device: Device) {
        url = StatsClient.url(base: device.baseURL, path: "/?v=\(device.relayed ?? screen.rawValue)")!
        keys = RemoteKeys(mac: device.isMac)
        let cfg = WKWebViewConfiguration()
        // keep Terminal and VNC running while another tab is showing
        cfg.preferences.inactiveSchedulingPolicy = .none
        // the app has its own tabs and stats, so hide the page's header to give the screen the room
        let css = "header,nav{display:none!important}"
        let js = "const s=document.createElement('style');s.textContent='\(css)';document.documentElement.appendChild(s);"
            // stop iOS zooming the page when the terminal's small hidden text field gets focus
            + "const v=document.querySelector('meta[name=viewport]');"
            + "if(v)v.content='width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover';"
        cfg.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        if screen != .term, let u = Bundle.main.url(forResource: "Remote", withExtension: "js"), let code = try? String(contentsOf: u, encoding: .utf8) {
            // a module, so it can share noVNC's own connection
            let module = code.replacingOccurrences(of: "__MAC__", with: device.isMac ? "true" : "false")
            let text = String(decoding: try! JSONEncoder().encode(module), as: UTF8.self)
            let add = "if(/\\/novnc\\/vnc\\.html$/.test(location.pathname)){const s=document.createElement('script');s.type='module';"
                + "s.textContent=\(text).replace('__UI__',new URL('app/ui.js',location.href).href);document.head.append(s);}"
            cfg.userContentController.addUserScript(WKUserScript(source: add, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        }
        webView = WKWebView(frame: .zero, configuration: cfg)
        super.init()
        cfg.userContentController.add(Messages(self), name: "remote")
        keys.send = { [weak self] sym, down in self?.remote("key(\(sym),\(down))") }
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0.06, green: 0.07, blue: 0.08, alpha: 1)
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        reload()
    }

    /// Holds the session weakly: the web view keeps its message handlers alive.
    private final class Messages: NSObject, WKScriptMessageHandler {
        weak var session: WebSession?
        init(_ s: WebSession) { session = s }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            if let d = m.body as? [String: Any] { session?.heard(d) }
        }
    }

    private func heard(_ m: [String: Any]) {
        if let on = m["connected"] as? Bool {
            connected = on
            zoomed = m["zoomed"] as? Bool ?? false
            keys.forget()
            if on { applyTouch() }
        } else if let z = m["zoomed"] as? Bool { zoomed = z }
        if m["clicked"] != nil { keys.finish() }
    }

    /// Calls Remote.js inside the visible noVNC frame.
    private func remote(_ call: String) {
        webView.evaluateJavaScript("(function(){var f=document.querySelector('section.view.on iframe'),c=f&&f.contentWindow&&f.contentWindow.__cr;if(c)c.\(call);})()")
    }

    func setTouch(trackpad: Bool, pointer: Double, scroll: Double) {
        touch = (trackpad ? "trackpad" : "touch", pointer, scroll)
        applyTouch()
    }
    private func applyTouch() { remote("set('\(touch.0)',\(touch.1),\(touch.2))") }

    func toggleZoom() { remote("toggleZoom()") }

    func type(_ text: String) {
        remote("type(\(String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)))")
    }

    func reload() {
        keys.releaseAll()
        zoomed = false
        connected = false
        phase = .loading
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { phase = .ready }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }

    private func fail(_ error: Error) {
        let e = error as NSError
        // cancelled by a reload, or by our own .cancel of an error page (WebKitErrorDomain 102)
        if e.code == NSURLErrorCancelled || (e.domain == "WebKitErrorDomain" && e.code == 102) { return }
        phase = .failed(StatsClient.describe(error))
    }

    /// Without this a 502 from the proxy would count as a loaded page and show a blank screen.
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 400 else { return .allow }
        phase = .failed(StatsClient.describe(StatsClient.BadResponse(status: http.statusCode)))
        return .cancel
    }

    /// Try a failed page again; a working one is left alone so live sessions survive.
    func retryIfFailed() { if case .failed = phase { reload() } }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { reload() }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let u = action.request.url, action.targetFrame?.isMainFrame ?? true else { return .allow }
        if u.host() == url.host() { return .allow }
        if u.scheme == "https" || u.scheme == "http" { await UIApplication.shared.open(u) }
        return .cancel
    }
}

struct WebContainer: UIViewRepresentable {
    let session: WebSession
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        attach(to: v)
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { if session.webView.superview !== v { attach(to: v) } }
    private func attach(to v: UIView) {
        let w = session.webView
        w.removeFromSuperview()
        w.frame = v.bounds
        w.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        v.addSubview(w)
    }
}

struct WebScreen: View {
    @Environment(WebSessions.self) private var sessions
    @Environment(Monitor.self) private var monitor
    let screen: Screen
    let device: Device
    /// iPad layout: room for the title, and a sidebar to hide in full screen.
    var wide = false
    var onFullScreen: (Bool) -> Void = { _ in }
    @State private var full = false
    @State private var showStats = false
    @State private var showKeys = false
    @State private var showGuide = false
    @AppStorage("trackpad") private var trackpad = true
    @AppStorage("pointerSpeed") private var pointerSpeed = 1.0
    @AppStorage("scrollSpeed") private var scrollSpeed = 1.0
    @AppStorage("guideSeen") private var guideSeen = false
    @AppStorage("guideSeenMac") private var guideSeenMac = false
    @Environment(\.scenePhase) private var scene
    @Environment(Fleet.self) private var fleet

    var body: some View {
        let session = sessions.session(screen, on: device)
        ZStack {
            Color(red: 0.06, green: 0.07, blue: 0.08).ignoresSafeArea()
            VStack(spacing: 0) {
                WebContainer(session: session)
                    .opacity(session.phase == .ready ? 1 : 0)
                if showKeys, session.connected { RemoteKeyboard(keys: session.keys) { session.type($0) } }
            }
            switch session.phase {
            case .ready: EmptyView()
            case .loading: ProgressView().controlSize(.large)
            case .failed(let why):
                UnreachableView(device: device, detail: why, lastSeen: nil) { session.reload() }
            }
        }
        .environment(\.colorScheme, .dark)
        .overlay(alignment: .top) {
            // the page can keep showing its last picture after the connection is gone
            if session.phase == .ready, !monitor.online, monitor.lastError != nil {
                Label("Can't reach \(device.name). \(device.offlineHint)", systemImage: "wifi.exclamationmark")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.red.opacity(0.85), in: Capsule())
                    .padding(8)
            } else if monitor.online, !monitor.screenUp {
                Label("Screen Sharing is off on \(device.name).", systemImage: "display.trianglebadge.exclamationmark")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.red.opacity(0.85), in: Capsule())
                    .padding(8)
            }
        }
        // every good poll retries a failed page, including right after switching back to this device
        .onChange(of: monitor.lastSeen) { if monitor.online { session.retryIfFailed() } }
        .overlay(alignment: .topTrailing) {
            if full {
                HStack(spacing: 10) {
                    if session.connected {
                        Button { showKeys.toggle() } label: {
                            Image(systemName: showKeys ? "keyboard.chevron.compact.down" : "keyboard").padding(10)
                                .background(.ultraThinMaterial, in: Capsule())
                        }
                        .accessibilityLabel(showKeys ? "Hide keyboard" : "Show keyboard")
                    }
                    Button { full = false } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left").padding(10)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel("Exit full screen")
                }
                .padding(8)
            }
        }
        // before the title and buttons: outside them, it hides both in the iPad layout
        .inspector(isPresented: Binding(get: { showStats && !full }, set: { if !full { showStats = $0 } })) {
            ScrollView {
                if monitor.online, let s = monitor.stats {
                    StatsCards(stats: s, minWidth: 220).padding()
                } else {
                    UnreachableView(device: device, detail: monitor.lastError, lastSeen: monitor.lastSeen,
                                    connecting: monitor.lastError == nil) { monitor.refreshNow() }
                        .padding(.top, 60)
                }
            }
            .background(Color(.systemGroupedBackground))
            .inspectorColumnWidth(min: 260, ideal: 300, max: 380)
            .presentationDetents([.medium, .large])
        }
        .navigationTitle(wide ? "\(device.name) \(screen.title(on: device))" : screen.title(on: device))
        .toolbar(removing: wide ? nil : .title)   // no room beside the buttons on iPhone; the tab already names the screen
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if screen != .term, session.connected {
                    Button(showKeys ? "Hide Keyboard" : "Keyboard", systemImage: showKeys ? "keyboard.chevron.compact.down" : "keyboard") { showKeys.toggle() }
                    Menu("Touch and Zoom", systemImage: trackpad ? "rectangle.and.hand.point.up.left" : "hand.tap") {
                        Picker("Fingers", selection: $trackpad) {
                            Label("Trackpad", systemImage: "rectangle.and.hand.point.up.left").tag(true)
                            Label("Touch Screen", systemImage: "hand.tap").tag(false)
                        }
                        speed("Pointer Speed", $pointerSpeed)
                        speed("Scroll Speed", $scrollSpeed)
                        Button(session.zoomed ? "Fit to Window" : "Zoom In",
                               systemImage: session.zoomed ? "minus.magnifyingglass" : "plus.magnifyingglass") { session.toggleZoom() }
                        Button("Gestures", systemImage: "questionmark.circle") { showGuide = true }
                    }
                }
                if device.relayed == nil || monitor.stats != nil {
                    Button("Stats", systemImage: "gauge.with.dots.needle.50percent") { showStats.toggle() }
                }
                Button("Reconnect", systemImage: "arrow.clockwise") { session.reload() }
                Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") { full = true }
            }
        }
        .toolbar(full ? .hidden : .automatic, for: .navigationBar, .tabBar)
        .statusBarHidden(full)
        .onChange(of: full) { onFullScreen(full) }
        .onChange(of: [trackpad ? 1 : 0, pointerSpeed, scrollSpeed], initial: true) {
            session.setTouch(trackpad: trackpad, pointer: pointerSpeed, scroll: scrollSpeed)
        }
        // the first time a screen opens, say what the fingers do
        .onChange(of: session.connected, initial: true) {
            guard screen != .term, session.connected, !(device.isMac ? guideSeenMac : guideSeen) else { return }
            if device.isMac { guideSeenMac = true } else { guideSeen = true }
            showGuide = true
        }
        .onChange(of: scene) { if scene != .active { session.keys.releaseAll() } }
        .onChange(of: fleet.adding?.id) { if fleet.adding != nil { showGuide = false; if !wide { showStats = false } } }
        .sheet(isPresented: $showGuide) {
            GestureGuide(mac: device.isMac, trackpad: trackpad).presentationDetents([.medium, .large])
        }
    }

    private func speed(_ title: String, _ value: Binding<Double>) -> some View {
        Picker(title, selection: value) {
            Text("Slow").tag(0.6)
            Text("Normal").tag(1.0)
            Text("Fast").tag(1.7)
        }
        .pickerStyle(.menu)
    }
}
