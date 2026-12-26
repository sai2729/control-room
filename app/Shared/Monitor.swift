import Foundation
import Observation

/// Polls the dashboard while running and keeps a short history for the sparklines.
@MainActor
@Observable
final class Monitor {
    private(set) var stats: Stats?
    private(set) var online = false
    /// False when the computer answers but its screen doesn't. Only known for a relayed computer.
    private(set) var screenUp = true
    private(set) var lastSeen: Date?
    private(set) var lastError: String?
    private(set) var cpuHistory: [Double] = []
    private(set) var memHistory: [Double] = []
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let session = StatsClient.makeSession()

    /// Fixed address (iOS, one monitor per device); nil means the address from the Mac app's Settings.
    @ObservationIgnored private let fixedBase: String?

    /// A computer reached through another one's helper, under this name.
    @ObservationIgnored private let relayed: String?

    var baseURL: String { fixedBase ?? UserDefaults.standard.string(forKey: "baseURL") ?? "" }
    var interval: Double { max(2, UserDefaults.standard.double(forKey: "interval").nonZero ?? 3) }

    init(base: String? = nil, relayed: String? = nil, autostart: Bool = true) {
        fixedBase = base
        self.relayed = relayed
        if autostart { start() }
    }

    func start() {
        task?.cancel()
        dropIfOutdated()
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                try? await Task.sleep(for: .seconds(self?.interval ?? 3))
            }
        }
    }

    /// Stop polling (iOS background).
    func stop() {
        task?.cancel()
        task = nil
    }

    /// After a gap (app in the background, Mac asleep) the last numbers are no longer current:
    /// go back to "Connecting…" until a fresh poll answers, instead of showing them as live.
    private func dropIfOutdated() {
        guard online, let lastSeen, Date().timeIntervalSince(lastSeen) > interval + 25 else { return }
        online = false
        lastError = nil
    }

    func refreshNow() { start() }

    private func poll() async {
        dropIfOutdated()
        do {
            let s: Stats?
            var up = true
            if let relayed {
                let r = try await StatsClient.fetch(relayed: relayed, base: baseURL, session: session)
                if r.stats == nil {
                    guard let screen = r.screen else { return }            // the helper hasn't checked yet
                    guard screen else { throw StatsClient.BadResponse(asleep: true) }
                }
                s = r.stats
                up = r.screen ?? screenUp
            } else { s = try await StatsClient.fetch(base: baseURL, session: session) }
            guard !Task.isCancelled else { return }
            stats = s
            screenUp = up
            online = true
            failures = 0
            lastSeen = Date()
            lastError = nil
            guard let s else { return }
            if let t = s.cpu.total { push(&cpuHistory, t) }
            push(&memHistory, s.memFraction * 100)
        } catch {
            // being stopped or restarted is not a connection failure
            guard !Task.isCancelled, (error as? URLError)?.code != .cancelled else { return }
            failures += 1
            lastError = StatsClient.describe(error)
            // one blip is not "offline"; two misses in a row is
            if failures >= 2 { online = false }
        }
    }

    private func push(_ a: inout [Double], _ v: Double) {
        a.append(v)
        if a.count > 60 { a.removeFirst(a.count - 60) }
    }
}
