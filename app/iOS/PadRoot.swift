import SwiftUI

/// iPad: every device's screens are one tap away in the sidebar, next to the Home dashboard.
struct PadRoot: View {
    @Environment(Fleet.self) private var fleet
    @Binding var stored: Screen
    @State private var columns = NavigationSplitViewVisibility.all
    /// The sidebar as it was before full screen; nil when not in full screen.
    @State private var before: NavigationSplitViewVisibility?

    enum Place: Hashable { case overview, remote(Device, Screen) }

    /// Same saved device and screen as the iPhone layout, so resizing the window keeps your place.
    private var place: Place {
        guard let d = fleet.device, stored != .stats, Screen.on(d).contains(stored) else { return .overview }
        return .remote(d, stored)
    }

    private func go(_ p: Place) {
        switch p {
        case .overview: stored = .stats
        case .remote(let d, let s): fleet.select(d); stored = s
        }
    }

    private func setFull(_ on: Bool) {
        if on, before == nil {
            before = columns
            columns = .detailOnly
        } else if !on, let b = before {
            before = nil
            columns = b
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: Binding<Place?>(get: { place }, set: { if let p = $0 { go(p) } })) {
                Label("Home", systemImage: Screen.stats.icon).tag(Place.overview)
                ForEach(fleet.devices) { d in
                    Section {
                        ForEach(Screen.on(d).filter { $0 != .stats }) { s in
                            Label(s.title(on: d), systemImage: s.icon).tag(Place.remote(d, s))
                        }
                    } header: {
                        SidebarHeader(device: d).environment(fleet.monitor(for: d))
                    }
                }
            }
            .navigationTitle("Control Room")
            .navigationBarTitleDisplayMode(.inline)
            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
        } detail: {
            NavigationStack {
                switch place {
                case .overview:
                    HomeScreen(title: "Home") { go(.remote($0, $1)) }
                case .remote(let d, let s):
                    WebScreen(screen: s, device: d, wide: true) { setFull($0) }
                        .id(place)
                        .environment(fleet.monitor(for: d))
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        // a widget can switch device during full screen, and the new screen starts without it
        .onChange(of: place) { setFull(false) }
    }
}

private struct SidebarHeader: View {
    @Environment(Monitor.self) private var monitor
    let device: Device

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(device.name)
                StatusDot()
            }
            if monitor.online, let s = monitor.stats {
                Text("CPU \(s.cpu.total.map(Fmt.pct) ?? "–")  Memory \(Fmt.pct(s.memFraction * 100))")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .textCase(nil)
        .accessibilityElement(children: .combine)
    }
}
