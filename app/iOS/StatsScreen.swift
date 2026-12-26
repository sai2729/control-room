import SwiftUI

/// Shown instead of numbers whenever the device can't be reached.
struct UnreachableView: View {
    let device: Device
    let detail: String?
    let lastSeen: Date?
    var connecting = false
    let retry: () -> Void

    var body: some View {
        if connecting {
            ProgressView("Connecting to \(device.name)…")
        } else {
            ContentUnavailableView {
                Label("Can't reach \(device.name)", systemImage: "wifi.exclamationmark")
            } description: {
                Text(device.offlineHint)
                if let detail { Text(detail).font(.footnote) }
                if let lastSeen { Text("Last update \(lastSeen, style: .relative) ago").font(.footnote) }
            } actions: {
                Button("Try Again", action: retry).buttonStyle(.borderedProminent)
            }
        }
    }
}

enum StatKind { case cpu, memory, agents, disk, system, gpu, services, sleep }

/// Detailed numbers: everything in the panel beside a remote screen, or one subject when a Home tile is tapped.
struct StatsCards: View {
    @Environment(Monitor.self) private var monitor
    let stats: Stats
    let minWidth: CGFloat
    var only: StatKind?

    private func on(_ k: StatKind) -> Bool { only == nil || only == k }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minWidth), spacing: 14, alignment: .top)], spacing: 14) {
            if on(.cpu) { cpu }
            if on(.memory) { memory }
            if on(.agents) { ForEach(stats.agents ?? []) { agent($0) } }
            if on(.disk) { disk }
            if on(.system) { system }
            if on(.sleep), let s = stats.sleep { SleepCard(sleep: s) }
            if on(.gpu) { ForEach(stats.gpu ?? [], id: \.name) { gpu($0) } }
            if on(.services), !stats.services.isEmpty { services }
            if let p = stats.procs {
                if on(.memory) { apps("Top apps by memory", p.by_mem) }
                if on(.cpu) { apps("Top apps by CPU", p.by_cpu) }
            }
        }
    }

    private var cpu: some View {
        Card("CPU", icon: "cpu") {
            BigValue(stats.cpu.total.map(Fmt.pct) ?? "–", note: "\(stats.cpu.cores.count) cores")
            Sparkline(values: monitor.cpuHistory, color: .blue).frame(height: 44)
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(Array(stats.cpu.cores.enumerated()), id: \.offset) { _, c in Meter(fraction: c / 100, tint: .blue) }
            }
            .accessibilityHidden(true)
        }
    }

    private var memory: some View {
        Card("Memory", icon: "memorychip") {
            BigValue(Fmt.bytes(stats.memUsed), note: "of \(Fmt.bytes(stats.mem.total))")
            Meter(fraction: stats.memFraction, tint: .green)
            Sparkline(values: monitor.memHistory, color: .green).frame(height: 32)
            if stats.mem.swap_total > 0 {
                Line("Swap", "\(Fmt.bytes(stats.swapUsed)) of \(Fmt.bytes(stats.mem.swap_total))")
            }
        }
    }

    private func agent(_ a: Stats.Agent) -> some View {
        Card(a.name, icon: "", logo: a.id) {
            BigValue(Fmt.bytes(a.rss), note: "of \(Fmt.bytes(stats.mem.total)) memory")
            Meter(fraction: stats.mem.total > 0 ? a.rss / stats.mem.total : 0, tint: AgentLogo.color(a.id))
            Line("Processor", Fmt.pct(a.cpu))
            if a.sessions > 0 { Line("Open sessions", "\(a.sessions)") }
            Line("Programs", "\(a.n)")
            Divider()
            ForEach(a.parts, id: \.name) { p in
                Line(p.name + ((p.n ?? 1) > 1 ? " ×\(p.n ?? 1)" : ""), Fmt.bytes(p.rss))
            }
            Text("Includes the builds, tests and tools \(a.name) started.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var disk: some View {
        Card("Disk", icon: "internaldrive") {
            BigValue(Fmt.bytes(stats.disk.free, digits: 0), note: "free of \(Fmt.bytes(stats.disk.total, digits: 0))")
            Meter(fraction: stats.diskFraction, tint: .teal)
            if let io = stats.disk.io {
                Line("Read", Fmt.rate(io.read))
                Line("Write", Fmt.rate(io.write))
            }
        }
    }

    private var system: some View {
        Card("System", icon: "gearshape.2") {
            // macOS doesn't share its temperature sensors, so lead with the uptime there
            if let t = stats.hottest {
                BigValue("\(Int(t.c.rounded()))°C", note: "hottest sensor")
            } else {
                BigValue(Fmt.uptime(stats.uptime), note: "since restart")
            }
            Line("Download", Fmt.rate(stats.net?.rx))
            Line("Upload", Fmt.rate(stats.net?.tx))
            if stats.hottest != nil { Line("Up for", Fmt.uptime(stats.uptime)) }
            if let b = stats.battery { Line("Battery", "\(Fmt.pct(b.percent))\(b.charging ? ", plugged in" : "")") }
            Line("Load", stats.load.map { String(format: "%.2f", $0) }.joined(separator: "  "))
        }
    }

    private func gpu(_ g: Stats.GPU) -> some View {
        Card(g.name, icon: "square.stack.3d.up") {
            BigValue(Fmt.pct(g.util), note: "\(Int(g.temp))°C")
            Meter(fraction: g.util / 100, tint: .pink)
            if g.mem_total > 0 { Line("Memory", "\(Fmt.bytes(g.mem_used)) of \(Fmt.bytes(g.mem_total))") }
        }
    }

    private var services: some View {
        Card("Services", icon: "checklist") {
            ForEach(stats.services) { s in
                HStack {
                    Circle().fill(ServiceState.color(s.state)).frame(width: 8, height: 8)
                    Text(s.name).lineLimit(1)
                    Spacer()
                    Text(s.state).foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func apps(_ title: String, _ list: [Stats.Proc]) -> some View {
        Card(title, icon: "square.grid.2x2") {
            ForEach(list.prefix(6), id: \.name) { p in
                HStack {
                    Text(p.name + ((p.n ?? 1) > 1 ? " ×\(p.n ?? 1)" : "")).lineLimit(1)
                    Spacer()
                    Text(Fmt.pct(p.cpu)).foregroundStyle(.secondary)
                    Text(Fmt.bytes(p.rss)).foregroundStyle(.secondary).frame(minWidth: 76, alignment: .trailing)
                }
                .font(.subheadline)
                .monospacedDigit()
            }
        }
    }
}

enum ServiceState {
    static func color(_ s: String) -> Color {
        switch s {
        case "active": .green
        case "failed": .red
        case "activating", "reloading", "deactivating": .orange
        default: .gray
        }
    }
}

struct Card<Content: View>: View {
    let title: String
    let icon: String
    let logo: String?
    @ViewBuilder let content: Content
    init(_ title: String, icon: String, logo: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.icon = icon; self.logo = logo; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label { Text(title) } icon: {
                if let logo { AgentLogo(id: logo, size: 18) } else { Image(systemName: icon) }
            }
            .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }
}

struct BigValue: View {
    let value: String, note: String
    init(_ value: String, note: String) { self.value = value; self.note = note }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(value).font(.system(.largeTitle, design: .rounded).weight(.semibold)).monospacedDigit()
            Text(note).font(.subheadline).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }
}

struct Line: View {
    let label: String, value: String
    init(_ label: String, _ value: String) { self.label = label; self.value = value }
    var body: some View {
        HStack { Text(label).foregroundStyle(.secondary); Spacer(); Text(value).monospacedDigit() }
            .font(.subheadline)
    }
}

struct Meter: View {
    let fraction: Double
    let tint: Color
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(fraction >= 0.9 ? .red : fraction >= 0.75 ? .orange : tint)
                    .frame(width: g.size.width * min(1, max(0, fraction)))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

struct Sparkline: View {
    let values: [Double]
    let color: Color
    var body: some View {
        GeometryReader { g in
            let step = g.size.width / 59
            let x0 = g.size.width - CGFloat(max(0, values.count - 1)) * step
            Path { p in
                for (i, v) in values.enumerated() {
                    let pt = CGPoint(x: x0 + CGFloat(i) * step, y: g.size.height * (1 - min(100, max(0, v)) / 100))
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
            }
            .stroke(color, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}
