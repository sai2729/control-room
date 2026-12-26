import SwiftUI

/// Shape of GET /api/limits on a computer's helper, which asks CodexBar.
struct AgentLimits: Decodable, Sendable {
    struct Window: Decodable, Sendable, Identifiable {
        let id: String
        let label: String
        let used: Double
        /// Seconds since 1970, like the times below.
        let resets_at: Double?
        /// Set when it would run out before the reset at the average speed so far.
        let runs_out_at: Double?
        /// Where an even use of the limit would be by now, in percent; nil when it's too early to say.
        let expected: Double?
    }
    struct Provider: Decodable, Sendable, Identifiable {
        let id: String
        let name: String
        let at: Double?
        let windows: [Window]
        let error: String?
        let reading: Bool
    }
    let providers: [Provider]
}

/// Polls the first computer that can read the limits while the app is open. The helper decides how often to really read the limits.
@MainActor
@Observable
final class LimitsMonitor {
    private(set) var providers: [AgentLimits.Provider] = []
    private(set) var error: String?
    /// The computer that reads them; nil when none can, and then Home leaves the section out.
    private(set) var source: Device?
    @ObservationIgnored private var misses = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let session = StatsClient.makeSession()

    func start(_ devices: [Device]) {
        task?.cancel()
        let new = devices.first { $0.limits && $0.relayed == nil }
        if new?.id != source?.id { providers = []; error = nil }
        source = new
        guard new != nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                // soon again while a reading is on its way
                let soon = self.map { $0.misses > 0 || $0.providers.contains(where: \.reading) } ?? false
                try? await Task.sleep(for: .seconds(soon ? 4 : 20))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func poll() async {
        guard let source else { return }
        do {
            let new: AgentLimits = try await StatsClient.get("/api/limits", base: source.baseURL, session: session)
            guard !Task.isCancelled else { return }
            providers = new.providers
            error = nil
            misses = 0
        } catch {
            guard !Task.isCancelled, (error as? URLError)?.code != .cancelled else { return }
            misses += 1
            if misses >= 2 { self.error = StatsClient.describe(error) }     // one blip is not "offline"
        }
    }
}

/// The Claude or Codex logo (from CodexBar's resources), in the current color.
struct AgentLogo: View {
    let id: String
    let size: CGFloat
    var body: some View {
        Image("logo-\(id)").resizable().scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
    }
    static func color(_ id: String) -> Color { id == "claude" ? .orange : .cyan }
}

/// How much of the Claude and Codex plans is used, above the computers on Home.
struct LimitsSection: View {
    @Environment(LimitsMonitor.self) private var limits
    let columns: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("AI Limits").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if limits.providers.isEmpty {
                Group {
                    if let e = limits.error {
                        Label("Can't reach \(limits.source?.name ?? "the computer"), which reads the limits. \(e)", systemImage: "wifi.exclamationmark")
                    } else {
                        ProgressView().tint(.white)
                    }
                }
                .font(.footnote)
                .padding(16)
                .frame(maxWidth: .infinity, minHeight: 64)
                .background(Color.glass, in: RoundedRectangle(cornerRadius: 22))
            } else {
                Grid(horizontalSpacing: 28, verticalSpacing: 12) {
                    if columns > 1 {
                        GridRow { cards }
                    } else {
                        cards
                    }
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal)
    }

    @ViewBuilder private var cards: some View {
        ForEach(limits.providers) { LimitCard(provider: $0, offline: limits.error == nil ? nil : limits.source?.name ?? "the computer") }
    }
}

private struct LimitCard: View {
    let provider: AgentLimits.Provider
    /// The computer that reads the limits, when it can't be reached: these are the last numbers it sent.
    let offline: String?

    private var color: Color { AgentLogo.color(provider.id) }

    var body: some View {
        // the countdowns move on without a new reading
        TimelineView(.periodic(from: .now, by: 30)) { t in
            let now = t.date.timeIntervalSince1970
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    AgentLogo(id: provider.id, size: 24).foregroundStyle(color)
                        .frame(width: 38, height: 38)
                        .background(color.opacity(0.25), in: Circle())
                    Text(provider.name).font(.headline)
                    Spacer(minLength: 8)
                    if let note = note(now) { Text(note).font(.caption).foregroundStyle(.white.opacity(0.85)).multilineTextAlignment(.trailing) }
                }
                ForEach(provider.windows) { LimitRow(window: $0, color: color, now: now) }
                if let e = problem {
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.yellow)
                } else if provider.windows.isEmpty {
                    Group { ProgressView().tint(.white).frame(maxWidth: .infinity) }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.glass, in: RoundedRectangle(cornerRadius: 22))
        }
    }

    private var problem: String? { offline.map { "Can't reach \($0), which reads the limits" } ?? provider.error }

    /// Says when the numbers are not current. Claude is read every 3 minutes.
    private func note(_ now: Double) -> String? {
        guard let at = provider.at else { return nil }
        let age = now - at
        guard offline != nil || provider.error != nil || age > 600 else { return nil }
        return age < 60 ? "Last update just now" : "Last update \(Fmt.uptime(age)) ago"
    }
}

private struct LimitRow: View {
    let window: AgentLimits.Window
    let color: Color
    let now: Double

    var body: some View {
        // past its reset, the old number is wrong until the next reading
        let over = window.resets_at.map { $0 <= now } ?? false
        let ago = window.resets_at.map { now - $0 } ?? 0
        let used = over ? 0 : window.used
        let tint: Color = used >= 90 ? .red : used >= 75 ? .yellow : color
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label).font(.subheadline.weight(.semibold))
                Spacer()
                Text(over ? (ago < 600 ? "Just reset" : "Not known yet") : "\(Fmt.pct(used)) used").font(.system(.subheadline, design: .rounded).weight(.semibold)).monospacedDigit()
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18))
                    if used > 0 { Capsule().fill(tint).frame(width: max(8, g.size.width * used / 100)) }
                }
                .overlay(alignment: .leading) {
                    if !over, let e = window.expected {
                        // where even use would be by now, as CodexBar marks it
                        RoundedRectangle(cornerRadius: 1.5).fill(.white)
                            .frame(width: 3, height: 14)
                            .shadow(color: .black.opacity(0.6), radius: 1.5)
                            .offset(x: min(g.size.width - 3, max(0, g.size.width * e / 100 - 1.5)))
                    }
                }
            }
            .frame(height: 8)
            VStack(alignment: .leading, spacing: 3) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) { pace(over); Spacer(minLength: 8); reset(over, ago) }
                    VStack(alignment: .leading, spacing: 3) { pace(over); reset(over, ago) }
                }
                if !over, used >= 100 {
                    Label("Used up", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                } else if !over, let end = window.runs_out_at, end > now, window.used - (window.expected ?? 0) > 2 {   // not next to "On pace"
                    Label("May run out in \(Fmt.uptime(max(60, end - now)))", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                }
            }
            .font(.caption).foregroundStyle(.white.opacity(0.85)).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    /// Same words and rounding as CodexBar: used so far, against an even use of the whole window.
    @ViewBuilder private func pace(_ over: Bool) -> some View {
        if !over, let e = window.expected {
            let d = window.used - e
            Text(abs(d) <= 2 ? "On pace" : "\(Int(abs(d).rounded()))% in \(d > 0 ? "deficit" : "reserve")").fontWeight(.semibold)
        }
    }

    @ViewBuilder private func reset(_ over: Bool, _ ago: Double) -> some View {
        if let r = window.resets_at {
            Text(over ? "Reset \(ago < 60 ? "just now" : Fmt.uptime(ago) + " ago")" : "Resets in \(Fmt.uptime(max(60, r - now)))")
        }
    }
}
