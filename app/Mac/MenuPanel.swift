import SwiftUI
import AppKit

struct MenuPanel: View {
    @Environment(Monitor.self) private var monitor
    @AppStorage("sshTarget") private var sshTarget = ""
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let s = monitor.stats, monitor.online {
                metrics(s)
                Divider()
                services(s)
                if let top = s.procs?.by_mem.prefix(3), !top.isEmpty {
                    Divider()
                    topApps(Array(top))
                }
            } else {
                offline
            }
            Divider()
            buttons
            footer
        }
        .padding(14)
        .frame(width: 340)
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(monitor.online ? Color.green : (monitor.lastError == nil ? Color.gray : Color.red))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(monitor.stats?.host ?? "Control Room").font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { monitor.refreshNow() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .help("Refresh now")
        }
    }

    private var subtitle: String {
        if monitor.online, let s = monitor.stats {
            let load = s.load.prefix(3).map { String(format: "%.2f", $0) }.joined(separator: " ")
            return "Up \(Fmt.uptime(s.uptime)) · load \(load)"
        }
        if monitor.lastError == nil { return "Connecting…" }
        return "Offline"
    }

    private var offline: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(monitor.lastError ?? "Connecting…", systemImage: monitor.lastError == nil ? "hourglass" : "wifi.exclamationmark")
                .foregroundStyle(monitor.lastError == nil ? Color.secondary : Color.orange)
            if let seen = monitor.lastSeen {
                Text("Last update \(seen, style: .relative) ago").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: metrics

    @ViewBuilder
    private func metrics(_ s: Stats) -> some View {
        VStack(spacing: 9) {
            MetricRow(icon: "cpu", title: "CPU", value: s.cpu.total.map(Fmt.pct) ?? "–",
                      detail: "\(s.cpu.cores.count) cores", fraction: (s.cpu.total ?? 0) / 100,
                      history: monitor.cpuHistory, tint: .blue)
            MetricRow(icon: "memorychip", title: "RAM", value: "\(Fmt.bytes(s.memUsed)) of \(Fmt.bytes(s.mem.total, digits: 0))",
                      detail: "\(Fmt.bytes(s.mem.available)) free", fraction: s.memFraction,
                      history: monitor.memHistory, tint: .green)
            if s.mem.swap_total > 0 {
                MetricRow(icon: "arrow.left.arrow.right", title: "Swap", value: "\(Fmt.bytes(s.swapUsed)) of \(Fmt.bytes(s.mem.swap_total, digits: 0))",
                          detail: nil, fraction: s.swapUsed / s.mem.swap_total, history: nil, tint: .purple)
            }
            MetricRow(icon: "internaldrive", title: "Disk", value: "\(Fmt.bytes(s.disk.free, digits: 0)) free",
                      detail: Fmt.pct(s.diskFraction * 100) + " used", fraction: s.diskFraction, history: nil, tint: .teal)
            HStack(spacing: 14) {
                if let t = s.hottest {
                    Label("\(Int(t.c.rounded()))°C", systemImage: "thermometer.medium")
                        .foregroundStyle(t.c >= 85 ? .red : t.c >= 75 ? .orange : .primary)
                        .help(t.name)
                }
                Label(Fmt.rate(s.net?.rx), systemImage: "arrow.down")
                Label(Fmt.rate(s.net?.tx), systemImage: "arrow.up")
                Spacer()
            }
            .font(.callout)
            .monospacedDigit()
            if let g = s.gpu?.first {
                MetricRow(icon: "square.stack.3d.up", title: "GPU", value: Fmt.pct(g.util),
                          detail: "\(Fmt.bytes(g.mem_used)) VRAM", fraction: g.util / 100, history: nil, tint: .pink)
            }
        }
    }

    private func services(_ s: Stats) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Services").font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 5) {
                ForEach(s.services) { svc in
                    HStack(spacing: 6) {
                        Circle().fill(color(for: svc.state)).frame(width: 7, height: 7)
                        Text(svc.name).font(.callout).lineLimit(1).truncationMode(.middle)
                    }
                    .help("\(svc.name): \(svc.state)")
                }
            }
        }
    }

    private func color(for state: String) -> Color {
        switch state {
        case "active": .green
        case "failed": .red
        case "activating", "reloading", "deactivating": .orange
        default: .gray
        }
    }

    private func topApps(_ procs: [Stats.Proc]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Top apps by memory").font(.caption).foregroundStyle(.secondary)
            ForEach(procs, id: \.name) { p in
                HStack {
                    Text(p.name + ((p.n ?? 1) > 1 ? " ×\(p.n!)" : "")).lineLimit(1)
                    Spacer()
                    Text(Fmt.pct(p.cpu)).foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                    Text(Fmt.bytes(p.rss)).foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
                }
                .font(.callout)
                .monospacedDigit()
            }
        }
    }

    // MARK: actions

    private var screens: [(id: String, title: String, icon: String)] {
        var list = (monitor.stats?.vnc ?? [:]).sorted { $0.key < $1.key }.map { ($0.key, $0.value, "macwindow") }
        list.append(("term", "Web Terminal", "terminal"))
        list.append(("stats", "Full Stats", "chart.bar.xaxis"))
        return list
    }

    private var buttons: some View {
        VStack(spacing: 8) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(screens, id: \.id) { sc in
                    ActionButton(title: sc.title, icon: sc.icon) { open(sc.id) }
                        .contextMenu {
                            Button("Open in Browser") { Actions.openInBrowser(sc.id, base: monitor.baseURL) }
                        }
                }
            }
            if !sshTarget.isEmpty { ActionButton(title: "SSH in Terminal", icon: "apple.terminal", prominent: true) { Actions.openSSH() } }
        }
    }

    private func open(_ view: String) {
        if NSEvent.modifierFlags.contains(.option) {
            Actions.openInBrowser(view, base: monitor.baseURL)
            return
        }
        openWindow(id: "web", value: view)
        NSApp.activate()
    }

    private var footer: some View {
        HStack {
            SettingsLink { Text("Settings…") }
                .buttonStyle(.borderless)
                .simultaneousGesture(TapGesture().onEnded { NSApp.activate() })
            Spacer()
            Text("⌥-click opens in browser").font(.caption2).foregroundStyle(.tertiary)
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.borderless)
        }
        .font(.callout)
    }
}

struct MetricRow: View {
    let icon: String
    let title: String
    let value: String
    let detail: String?
    let fraction: Double
    let history: [Double]?
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundStyle(.secondary).frame(width: 16)
                Text(title).foregroundStyle(.secondary)
                Spacer()
                Text(value).fontWeight(.medium)
                if let detail { Text(detail).foregroundStyle(.secondary) }
            }
            .font(.callout)
            .monospacedDigit()
            ZStack(alignment: .bottom) {
                if let history, history.count > 1 {
                    Sparkline(values: history, color: tint).frame(height: 18)
                }
                Bar(fraction: fraction, tint: barTint)
            }
        }
    }

    private var barTint: Color { fraction >= 0.9 ? .red : fraction >= 0.75 ? .orange : tint }
}

struct Bar: View {
    let fraction: Double
    let tint: Color
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(tint).frame(width: max(3, g.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 5)
        .animation(.easeOut(duration: 0.4), value: fraction)
    }
}

struct Sparkline: View {
    let values: [Double]
    let color: Color
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height - 6
            let step = w / 59
            let x0 = w - CGFloat(values.count - 1) * step
            Path { p in
                for (i, v) in values.enumerated() {
                    let pt = CGPoint(x: x0 + CGFloat(i) * step, y: h - h * CGFloat(min(100, max(0, v)) / 100))
                    i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                }
            }
            .stroke(color.opacity(0.45), lineWidth: 1.2)
        }
    }
}

struct ActionButton: View {
    let title: String
    let icon: String
    var prominent = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).frame(width: 16)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.callout.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .background(prominent ? AnyShapeStyle(Color.accentColor.opacity(hover ? 0.85 : 1)) : AnyShapeStyle(Color.primary.opacity(hover ? 0.12 : 0.07)),
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
