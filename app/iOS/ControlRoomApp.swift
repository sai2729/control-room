import SwiftUI
import WidgetKit

@main
struct ControlRoomApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var fleet = Fleet()
    @State private var limits = LimitsMonitor()
    @State private var sessions = WebSessions()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(fleet)
                .environment(fleet.monitor)
                .environment(limits)
                .environment(sessions)
        }
        .onChange(of: fleet.devices) {
            sessions.keep(fleet.devices)
            if phase == .active { limits.start(fleet.devices); Task { await AppDelegate.register() } }
        }
        .onChange(of: phase, initial: true) { _, p in
            switch p {
            case .active:
                fleet.resume()
                limits.start(fleet.devices)
                WidgetCenter.shared.reloadAllTimelines()
                Task { await AppDelegate.register() }
            case .background:
                fleet.pause()
                limits.stop()
            default:
                break
            }
        }
    }
}

/// The saved computers and which one's screens are showing. All are polled while the app is open, since Home shows them together.
@MainActor
@Observable
final class Fleet {
    private(set) var devices: [Device]
    private var selected: String?
    /// The device a widget asked for, until Home has scrolled to it.
    var reveal: Device?
    /// The + sheet, with the link when a code was scanned outside the app.
    var adding: Adding?
    @ObservationIgnored private var monitors: [String: Monitor] = [:]
    @ObservationIgnored private var running = false
    @ObservationIgnored private var polling: Set<String> = []
    /// The last attempt to add each computer. They run one after another, so a cancelled one can't undo a newer one.
    @ObservationIgnored var attempts: [String: Task<Void, Never>] = [:]
    private let idle = Monitor(base: "", autostart: false)

    struct Adding: Identifiable { let id = UUID(); var link: PairLink? }

    init() {
        devices = DeviceStore.loadOrSeed()
        selected = UserDefaults.standard.string(forKey: "device")
    }

    /// Nil until a computer is added.
    var device: Device? { devices.first { $0.id == selected } ?? devices.first }
    var monitor: Monitor { device.map(monitor(for:)) ?? idle }
    func monitor(for d: Device) -> Monitor {
        if let m = monitors[d.id] { return m }
        let m = Monitor(base: d.baseURL, relayed: d.relayed, autostart: false)
        monitors[d.id] = m
        return m
    }

    private func sync() {
        for d in devices {
            if running, polling.insert(d.id).inserted { monitor(for: d).start() }
            if !running, polling.remove(d.id) != nil { monitor(for: d).stop() }
        }
    }

    func select(_ d: Device) {
        guard d.id != selected else { return }
        selected = d.id
        UserDefaults.standard.set(d.id, forKey: "device")
    }

    func resume() { running = true; sync() }
    func pause() { running = false; sync() }

    // MARK: Changing the list

    /// Adding a computer again updates it, keeping its place and the name you gave it.
    func add(_ new: Device) {
        let same = devices.filter { $0.relayed == nil && ($0.id == new.id || $0.baseURL == new.baseURL) }
        if let old = same.first(where: { $0.id == new.id }) ?? same.first {
            var d = new
            d.name = old.name
            // screens hold on to their monitor, so an unchanged computer keeps it
            same.filter { $0.id != d.id || $0.baseURL != d.baseURL }.forEach(forget)
            devices = devices.compactMap { x in
                if x == old { return d }
                if same.contains(x) { return nil }          // another entry for an address this computer has now
                guard x.relayed != nil, x.baseURL == old.baseURL, old.baseURL != d.baseURL else { return x }
                forget(x)                                   // reached through it, so it moves along
                var moved = x
                moved.baseURL = d.baseURL
                return moved
            }
            if let selected, same.contains(where: { $0.id == selected }) { self.selected = d.id; UserDefaults.standard.set(d.id, forKey: "device") }
        } else { devices.append(new) }
        changed()
        reveal = devices.first { $0.id == new.id }
        if running, let reveal { monitor(for: reveal).refreshNow() }
    }

    func rename(_ d: Device, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = devices.firstIndex(where: { $0.id == d.id }) else { return }
        devices[i].name = String(name.prefix(40))
        changed()
    }

    func move(_ d: Device, by n: Int) {
        guard let i = devices.firstIndex(where: { $0.id == d.id }), devices.indices.contains(i + n) else { return }
        devices.swapAt(i, i + n)
        changed()
    }

    /// Also asks the computer to forget this device. If it can't be reached, `controlroom remove` does that there.
    func remove(_ d: Device) {
        let gone = [d] + dependents(of: d)
        devices.removeAll(where: gone.contains)
        gone.forEach(forget)
        changed()
        if d.relayed == nil {
            Task { let _: StatsClient.Done? = try? await StatsClient.post("/api/unpair", [:], base: d.baseURL) }
        }
    }

    /// Computers reached through this one, which can't stay without it.
    func dependents(of d: Device) -> [Device] {
        d.relayed == nil ? devices.filter { $0.relayed != nil && $0.baseURL == d.baseURL } : []
    }

    private func forget(_ d: Device) {
        monitors.removeValue(forKey: d.id)?.stop()
        polling.remove(d.id)
    }

    private func changed() {
        DeviceStore.save(devices)
        sync()
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// controlroom://<device id> from the widgets shows that computer; controlroom://pair?… from a QR code offers to add one.
    func open(_ url: URL) -> Bool {
        if let link = PairLink(url) { adding = Adding(link: link); return true }
        guard url.scheme == "controlroom", let d = devices.first(where: { $0.id == url.host() }) else { return false }
        select(d)
        reveal = d
        return true
    }
}

/// Home, one of a computer's screens, or its terminal. The raw value is the helper's ?v= name.
struct Screen: RawRepresentable, Hashable, Identifiable, Sendable {
    let rawValue: String
    static let stats = Screen(rawValue: "stats"), term = Screen(rawValue: "term"), desktop = Screen(rawValue: "desktop"), agent = Screen(rawValue: "agent")
    var id: String { rawValue }

    func title(on d: Device) -> String {
        self == .stats ? "Home" : self == .term ? "Terminal" : d.screens.first { $0.id == rawValue }?.label ?? "Screen"
    }
    var icon: String { self == .stats ? "house.fill" : self == .term ? "terminal" : self == .agent ? "globe" : "macwindow" }

    static func on(_ d: Device) -> [Screen] {
        [.stats] + d.screens.map { Screen(rawValue: $0.id) } + (d.terminal && d.relayed == nil ? [.term] : [])
    }
}

struct RootView: View {
    @Environment(Fleet.self) private var fleet
    @Environment(\.horizontalSizeClass) private var width
    @AppStorage("screen") private var stored = Screen.stats

    var body: some View {
        // a narrow iPad window gets the iPhone layout
        let wide = UIDevice.current.userInterfaceIdiom == .pad && width == .regular
        Group {
            if wide { PadRoot(stored: $stored) } else { PhoneRoot(stored: $stored) }
        }
        .tint(.blue)
        .preferredColorScheme(.dark)     // the dashboard's evening background and the remote screens are both dark
        // the widgets show stats, so they open stats
        .onOpenURL { if fleet.open($0) { stored = .stats } }
        .sheet(item: Bindable(fleet).adding) { AddComputer(link: $0.link).environment(fleet) }
    }
}

/// iPhone: tabs for one device at a time, with a device menu.
struct PhoneRoot: View {
    @Environment(Fleet.self) private var fleet
    @Binding var stored: Screen

    var body: some View {
        let device = fleet.device
        let screens = device.map(Screen.on) ?? [.stats]
        let current = screens.contains(stored) ? stored : .stats
        TabView(selection: Binding(get: { current }, set: { stored = $0 })) {
            ForEach(screens) { s in
                Tab(title(s, device), systemImage: s.icon, value: s) {
                    NavigationStack {
                        Group {
                            if s == .stats {
                                HomeScreen(title: "Control Room") { fleet.select($0); stored = $1 }
                            } else if let device {
                                WebScreen(screen: s, device: device).id(device)
                                    .toolbar { ToolbarItem(placement: .topBarLeading) { DevicePicker() } }
                            }
                        }
                    }
                }
            }
        }
        // picking a computer without the current screen shows its main screen, not Home
        .onChange(of: device) { if let device, !Screen.on(device).contains(stored) { stored = Screen.on(device).contains(.desktop) ? .desktop : .stats } }
    }

    /// "Mac Screen" says which computer it is, when the name is short enough for a tab.
    private func title(_ s: Screen, _ d: Device?) -> String {
        guard let d, s != .stats else { return "Home" }
        return d.isMac && d.name.count <= 6 ? "\(d.name) \(s.title(on: d))" : s.title(on: d)
    }
}

struct DevicePicker: View {
    @Environment(Fleet.self) private var fleet

    var body: some View {
        Menu {
            Picker("Device", selection: Binding(get: { fleet.device }, set: { if let d = $0 { fleet.select(d) } })) {
                ForEach(fleet.devices) { Label($0.name, systemImage: $0.icon).tag(Optional($0)) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: fleet.device?.icon ?? "desktopcomputer")
                Text(fleet.device?.name ?? "").fontWeight(.semibold)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .fixedSize()
        }
        .accessibilityLabel("Device: \(fleet.device?.name ?? "none")")
    }
}
