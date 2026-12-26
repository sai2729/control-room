import SwiftUI

/// The dashboard, laid out like Apple's Home app: one section per device, tiles to open its screens,
/// and tiles with live numbers that open the details when tapped.
struct HomeScreen: View {
    @Environment(Fleet.self) private var fleet
    @Environment(LimitsMonitor.self) private var limits
    let title: String
    let open: (Device, Screen) -> Void
    @State private var width: CGFloat = 0
    @State private var detail: Detail?

    struct Detail: Identifiable, Hashable {
        let device: Device, kind: StatKind
        var id: Self { self }
    }

    var body: some View {
        let columns = max(1, min(fleet.devices.count, Int(width / 340)))
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if fleet.devices.isEmpty { Welcome() } else { Chips { detail = Detail(device: $0, kind: $1) } }
                if limits.source != nil { LimitsSection(columns: columns) }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 28, alignment: .top), count: columns), spacing: 30) {
                    ForEach(fleet.devices) { d in
                        DeviceSection(device: d, open: { open(d, $0) }, show: { detail = Detail(device: d, kind: $0) })
                            .environment(fleet.monitor(for: d))
                            .id(d.id)
                    }
                }
                .padding(.horizontal)
            }
            .padding(.bottom, 24)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task(id: fleet.reveal) { await reveal(proxy) }
        }
        .refreshable {
            for d in fleet.devices { fleet.monitor(for: d).refreshNow() }
            limits.start(fleet.devices)
        }
        .background { DuskBackground() }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("Add a Computer", systemImage: "plus") { fleet.adding = .init() } } }
        .onChange(of: fleet.adding?.id) { if fleet.adding != nil { detail = nil } }        // a scanned code must not wait behind it
        .sheet(item: $detail) { d in
            DetailSheet(detail: d).environment(fleet.monitor(for: d.device))
        }
    }

    /// Brings the device a widget asked for into view, again while the sections above it are still filling in.
    private func reveal(_ proxy: ScrollViewProxy) async {
        guard let d = fleet.reveal else { return }
        detail = nil
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(350))
            if Task.isCancelled { break }
            let settled = fleet.devices.allSatisfy { fleet.monitor(for: $0).lastSeen != nil || fleet.monitor(for: $0).lastError != nil }
            withAnimation { proxy.scrollTo(d.id, anchor: .top) }
            if settled { break }
        }
        if fleet.reveal == d { fleet.reveal = nil }
    }
}

/// Home before any computer is added.
private struct Welcome: View {
    @Environment(Fleet.self) private var fleet
    var body: some View {
        ContentUnavailableView {
            Label("No Computers Yet", systemImage: "desktopcomputer")
        } description: {
            Text("Add your Mac or Linux computers to see how they're doing and open their screens from here.")
        } actions: {
            Button("Add a Computer") { fleet.adding = .init() }.buttonStyle(.borderedProminent)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, minHeight: 420)
    }
}

/// Evening sky: deep blue at the top, through violet, to a warm glow near the horizon.
struct DuskBackground: View {
    private static func c(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r / 255, green: g / 255, blue: b / 255) }

    var body: some View {
        MeshGradient(width: 3, height: 4, points: [
            [0, 0], [0.5, 0], [1, 0],
            [0, 0.3], [0.62, 0.26], [1, 0.36],
            [0, 0.68], [0.38, 0.62], [1, 0.7],
            [0, 1], [0.5, 1], [1, 1],
        ], colors: [
            Self.c(14, 22, 58), Self.c(24, 34, 86), Self.c(20, 44, 92),
            Self.c(44, 42, 112), Self.c(72, 58, 142), Self.c(46, 74, 140),
            Self.c(112, 62, 132), Self.c(150, 76, 128), Self.c(106, 66, 140),
            Self.c(186, 98, 88), Self.c(168, 80, 100), Self.c(126, 62, 116),
        ])
        .overlay(.black.opacity(0.36))      // keeps white text readable over the warm part
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

extension Color {
    /// Tiles let the background's colors through.
    static let glass = Color.white.opacity(0.14)
    static let lavender = Color(red: 0.72, green: 0.68, blue: 1)
}

/// Summary pills across the top, like Climate and Lights in the Home app.
private struct Chips: View {
    @Environment(Fleet.self) private var fleet
    let show: (Device, StatKind) -> Void

    private struct Chip: Identifiable { let id: String, icon: String, color: Color, title: String, value: String, device: Device, kind: StatKind }

    private var chips: [Chip] {
        fleet.devices.flatMap { d -> [Chip] in
            let m = fleet.monitor(for: d)
            guard m.online, let s = m.stats else { return [] }
            var out: [Chip] = []
            if let t = s.hottest {
                out.append(Chip(id: d.id + "t", icon: "thermometer.medium", color: .orange, title: "Temperature", value: "\(Int(t.c.rounded()))°C", device: d, kind: .system))
            }
            if !s.services.isEmpty {
                let bad = s.services.filter { $0.state != "active" }.count
                out.append(Chip(id: d.id + "s", icon: bad == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", color: bad == 0 ? .green : .yellow,
                                title: "Services", value: bad == 0 ? "All running" : "\(bad) not running", device: d, kind: .services))
            }
            if let z = s.sleep {
                out.append(Chip(id: d.id + "z", icon: "moon.zzz.fill", color: .lavender, title: "\(d.name) Sleep", value: z.short, device: d, kind: .sleep))
            }
            if let b = s.battery {
                out.append(Chip(id: d.id + "b", icon: b.charging ? "battery.100percent.bolt" : "battery.\(b.percent > 87 ? 100 : b.percent > 62 ? 75 : b.percent > 37 ? 50 : b.percent > 12 ? 25 : 0)percent",
                                color: !b.charging && b.percent <= 20 ? .red : .green,
                                title: "\(d.name) Battery", value: Fmt.pct(b.percent), device: d, kind: .system))
            }
            return out
        }
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(chips) { c in
                    Button { show(c.device, c.kind) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: c.icon).foregroundStyle(c.color).font(.title3)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(c.title).font(.footnote.weight(.semibold))
                                Text(c.value).font(.footnote).foregroundStyle(.white.opacity(0.85)).monospacedDigit()
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Color.glass, in: Capsule())
                    }
                    .buttonStyle(.tile)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal)
        }
        .scrollIndicators(.hidden)
        .foregroundStyle(.white)
    }
}

private struct DeviceSection: View {
    @Environment(Monitor.self) private var monitor
    @Environment(Fleet.self) private var fleet
    @State private var renaming = false
    @State private var removing = false
    @State private var name = ""
    let device: Device
    let open: (Screen) -> Void
    let show: (StatKind) -> Void

    @Environment(\.dynamicTypeSize) private var type

    private var grid: [GridItem] { type.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 150), spacing: 12)] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 8) {
                    Text(device.name).font(.title2.bold())
                    StatusDot()
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                Spacer()
                Menu {
                    Button("Rename", systemImage: "pencil") { name = device.name; renaming = true }
                    if fleet.devices.first != device { Button("Move Up", systemImage: "arrow.up") { withAnimation { fleet.move(device, by: -1) } } }
                    if fleet.devices.last != device { Button("Move Down", systemImage: "arrow.down") { withAnimation { fleet.move(device, by: 1) } } }
                    Button("Remove", systemImage: "trash", role: .destructive) { removing = true }
                } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.semibold)).frame(width: 44, height: 28).contentShape(Rectangle())
                }
                .accessibilityLabel("Options for \(device.name)")
            }
            .alert("Rename Computer", isPresented: $renaming) {
                TextField("Name", text: $name)
                Button("Save") { fleet.rename(device, to: name) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Remove \(device.name)?", isPresented: $removing, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { withAnimation { fleet.remove(device) } }
            } message: { 
                let others = fleet.dependents(of: device).map(\.name)
                Text((others.isEmpty ? "" : "\(others.formatted()) is reached through it and goes too. ") + "To add it again, scan a new code on the computer.")
            }
            let row = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
            row {
                ForEach(Screen.on(device).filter { $0 != .stats }) { s in
                    LaunchTile(title: s.title(on: device), icon: s.icon, color: s.color, live: monitor.online && (s != .desktop || monitor.screenUp)) { open(s) }
                        .accessibilityLabel("Open \(device.name) \(s.title(on: device))")
                }
            }
            if monitor.online, !monitor.screenUp {
                Label("Screen Sharing is off on this Mac", systemImage: "display.trianglebadge.exclamationmark")
                    .font(.footnote).foregroundStyle(.white.opacity(0.85))
            }
            if monitor.online, let s = monitor.stats {
                LazyVGrid(columns: grid, spacing: 12) { stats(s) }
            } else if !monitor.online || device.relayed == nil {
                UnreachableView(device: device, detail: monitor.lastError, lastSeen: monitor.lastSeen,
                                connecting: monitor.lastError == nil) { monitor.refreshNow() }
                    .padding()
                    .frame(maxWidth: .infinity, minHeight: 200)
                    .background(Color.glass, in: RoundedRectangle(cornerRadius: 22))
            }
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder private func stats(_ s: Stats) -> some View {
        StatTile("Processor", icon: "cpu", color: .cyan, value: s.cpu.total.map(Fmt.pct) ?? "–", note: "\(s.cpu.cores.count) cores",
                 level: (s.cpu.total ?? 0) / 100, history: monitor.cpuHistory) { show(.cpu) }
        StatTile("Memory", icon: "memorychip", color: .green, value: Fmt.pct(s.memFraction * 100), note: "\(Fmt.bytes(s.memUsed)) used",
                 level: s.memFraction, history: monitor.memHistory) { show(.memory) }
        ForEach(s.agents ?? []) { a in
            StatTile(a.name, icon: "", logo: a.id, color: AgentLogo.color(a.id), value: Fmt.bytes(a.rss), note: "\(Fmt.pct(a.cpu)) processor",
                     level: s.mem.total > 0 ? a.rss / s.mem.total : 0) { show(.agents) }
        }
        StatTile("Storage", icon: "internaldrive", color: .teal, value: Fmt.bytes(s.disk.free, digits: 0), note: "free of \(Fmt.bytes(s.disk.total, digits: 0))",
                 level: s.diskFraction) { show(.disk) }
        if let t = s.hottest {
            StatTile("Temperature", icon: "thermometer.medium", color: .orange, value: "\(Int(t.c.rounded()))°C", note: "up \(Fmt.uptime(s.uptime))") { show(.system) }
        } else {
            StatTile("Uptime", icon: "clock", color: .orange, value: Fmt.uptime(s.uptime), note: "since restart") { show(.system) }
        }
        ForEach(s.gpu ?? [], id: \.name) { g in
            StatTile("Graphics", icon: "square.stack.3d.up", color: .pink, value: Fmt.pct(g.util), note: "\(Int(g.temp))°C", level: g.util / 100) { show(.gpu) }
        }
        StatTile("Network", icon: "arrow.up.arrow.down", color: .mint, value: Fmt.rate(s.net?.rx), note: "\(Fmt.rate(s.net?.tx)) up") { show(.system) }
        if !s.services.isEmpty {
            let on = s.services.filter { $0.state == "active" }.count
            StatTile("Services", icon: "checklist", color: on == s.services.count ? .green : .yellow, value: "\(on) of \(s.services.count)", note: "running") { show(.services) }
        }
        if let z = s.sleep {
            StatTile("Sleep", icon: "moon.zzz", color: .lavender, value: z.short, note: z.in == nil ? "kept on by an app" : "until it sleeps") { show(.sleep) }
        }
    }
}

extension Stats.Sleep {
    var short: String { self.in.map { $0 < 60 ? "Under 1m" : Fmt.uptime($0) } ?? "Awake" }
}

extension Screen {
    var color: Color { self == .agent ? .orange : self == .term ? .black : .blue }
}

struct StatusDot: View {
    @Environment(Monitor.self) private var monitor
    var body: some View {
        let connecting = !monitor.online && monitor.lastError == nil
        Circle().fill(monitor.online ? .green : connecting ? .gray : .red)
            .frame(width: 8, height: 8)
            .accessibilityLabel(monitor.online ? "Online" : connecting ? "Connecting" : "Offline")
    }
}

/// Bright, like an accessory that is switched on.
private struct LaunchTile: View {
    let title: String, icon: String, color: Color, live: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(color.gradient, in: Circle())
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(live ? .black : .white).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(live ? AnyShapeStyle(.white.opacity(0.9)) : AnyShapeStyle(Color.glass), in: RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(.tile)
    }
}

private struct StatTile: View {
    let title: String, icon: String, logo: String?, color: Color, value: String, note: String
    let level: Double?, history: [Double]
    let action: () -> Void

    init(_ title: String, icon: String, logo: String? = nil, color: Color, value: String, note: String, level: Double? = nil, history: [Double] = [], action: @escaping () -> Void) {
        self.title = title; self.icon = icon; self.logo = logo; self.color = color; self.value = value; self.note = note
        self.level = level; self.history = history; self.action = action
    }

    var body: some View {
        let full = (level ?? 0) >= 0.9      // red on the violet background is hard to see, so it is filled in
        let tint: Color = full ? .red : (level ?? 0) >= 0.75 ? .orange : color
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(full ? AnyShapeStyle(.red) : AnyShapeStyle(tint.opacity(0.25)))
                        if let level {
                            Circle().trim(from: 0, to: min(1, max(0.01, level)))
                                .stroke(full ? .white : tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .padding(1.5)
                        }
                        Group {
                            if let logo { AgentLogo(id: logo, size: 21) } else { Image(systemName: icon).font(.system(size: 15, weight: .semibold)) }
                        }
                        .foregroundStyle(full ? .white : tint)
                    }
                    .frame(width: 38, height: 38)
                    if history.count > 1 { Sparkline(values: history, color: tint).frame(height: 30) } else { Spacer(minLength: 0) }
                }
                Spacer(minLength: 10)
                Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
                Text(value).font(.system(.title2, design: .rounded).weight(.semibold)).monospacedDigit().contentTransition(.numericText())
                Text(note).font(.caption).foregroundStyle(.white.opacity(0.85)).monospacedDigit()
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 138, alignment: .leading)
            .background(Color.glass, in: RoundedRectangle(cornerRadius: 22))
            .contentShape(RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(.tile)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(value), \(note)")
        .accessibilityAddTraits(.isButton)
    }
}

/// Tiles shrink a little while pressed, as in the Home app.
struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == TileButtonStyle { static var tile: TileButtonStyle { TileButtonStyle() } }

private struct DetailSheet: View {
    @Environment(Monitor.self) private var monitor
    @Environment(\.dismiss) private var dismiss
    let detail: HomeScreen.Detail

    var body: some View {
        NavigationStack {
            ScrollView {
                if monitor.online, let s = monitor.stats {
                    StatsCards(stats: s, minWidth: 300, only: detail.kind).padding()
                } else {
                    UnreachableView(device: detail.device, detail: monitor.lastError, lastSeen: monitor.lastSeen,
                                    connecting: monitor.lastError == nil) { monitor.refreshNow() }
                        .padding(.top, 60)
                }
            }
            .navigationTitle(detail.device.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }
}
