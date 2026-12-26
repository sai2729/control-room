import Foundation

/// A computer in Control Room. Its helper (the `helper` folder) answers /api/stats and shows its screens at /?v=<screen>.
struct Device: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case mac, linux }
    struct Display: Codable, Hashable, Sendable { let id: String, label: String }

    var id: String
    var name: String
    var kind: Kind
    var laptop = false
    var baseURL: String
    var screens: [Display]
    var terminal = true
    /// Its helper can read the Claude and Codex limits.
    var limits = false
    /// Set for a computer reached through another one's helper at `baseURL`, under this name. It has no terminal.
    var relayed: String?

    var isMac: Bool { kind == .mac }
    var icon: String { laptop ? "laptopcomputer" : isMac ? "macmini" : "desktopcomputer" }
    /// Hint shown when it can't be reached.
    var offlineHint: String {
        relayed != nil ? "The Mac it is connected through must be awake too."
            : isMac ? "Is Tailscale connected? The Mac may also be asleep." : "Is Tailscale connected?"
    }
}

/// The saved computers, shared by the app and its widgets.
enum DeviceStore {
    private static let key = "devices"
    private static var defaults: UserDefaults {
        (Bundle.main.object(forInfoDictionaryKey: "AppGroup") as? String).flatMap { $0.isEmpty ? nil : UserDefaults(suiteName: $0) } ?? .standard
    }

    static func load() -> [Device] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Device].self, from: $0) } ?? []
    }

    static func save(_ devices: [Device]) { defaults.set(try? JSONEncoder().encode(devices), forKey: key) }

    /// The app's first start: Local/Seed.json (not in the repository) can hold computers to begin with.
    static func loadOrSeed() -> [Device] {
        if defaults.data(forKey: key) == nil, let url = Bundle.main.url(forResource: "Seed", withExtension: "json"),
           let data = try? Data(contentsOf: url), let seed = try? JSONDecoder().decode([Device].self, from: data) { save(seed) }
        return load()
    }
}

/// What a computer's QR code holds: its address in the tailnet and a one-time code.
struct PairLink: Hashable, Sendable {
    let host: String, code: String

    init?(_ url: URL) {
        guard url.scheme == "controlroom", url.host() == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let h = items.first(where: { $0.name == "h" })?.value?.lowercased(), let c = items.first(where: { $0.name == "c" })?.value,
              // only computers in a Tailscale network, so a code can't send the app anywhere else
              h.wholeMatch(of: /([a-z0-9-]+\.)+ts\.net(:[0-9]{1,5})?/) != nil, c.wholeMatch(of: /[A-Za-z0-9_-]{16,64}/) != nil else { return nil }
        host = h; code = c
    }
    init?(text: String) {
        guard let u = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(u)
    }

    var baseURL: String { "https://\(host)" }
    /// "studio" from studio.tail1234.ts.net:9443
    var shortName: String { String(host.prefix { $0 != "." }) }

    /// Shape of GET /api/info and of the answer to a good code.
    private struct Info: Decodable {
        let id: String, name: String, kind: String, laptop: Bool, screens: [Device.Display], terminal: Bool, limits: Bool
    }

    func pair() async throws -> Device {
        // the first secure connection to a new computer can take a while
        let i: Info = try await StatsClient.post("/api/pair", ["code": code], base: baseURL, session: StatsClient.makeSession(timeout: 30))
        return Device(id: i.id, name: i.name, kind: .init(rawValue: i.kind) ?? .linux, laptop: i.laptop, baseURL: baseURL,
                      screens: i.screens, terminal: i.terminal, limits: i.limits)
    }
}
