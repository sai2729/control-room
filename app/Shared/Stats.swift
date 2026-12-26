import Foundation

/// Shape of GET /api/stats on a computer's helper.
struct Stats: Decodable, Sendable {
    struct CPU: Decodable, Sendable { let total: Double?; let cores: [Double] }
    struct Mem: Decodable, Sendable { let total: Double; let available: Double; let swap_total: Double; let swap_free: Double }
    struct IO: Decodable, Sendable { let read: Double; let write: Double }
    struct Disk: Decodable, Sendable { let total: Double; let free: Double; let io: IO? }
    struct Net: Decodable, Sendable { let rx: Double; let tx: Double }
    struct Temp: Decodable, Sendable { let name: String; let c: Double }
    struct GPU: Decodable, Sendable { let name: String; let util: Double; let mem_used: Double; let mem_total: Double; let temp: Double }
    struct Proc: Decodable, Sendable { let name: String; let cpu: Double; let rss: Double; let n: Int? }
    struct Procs: Decodable, Sendable { let count: Int; let by_cpu: [Proc]; let by_mem: [Proc] }
    struct Service: Decodable, Sendable, Identifiable { let name: String; let state: String; var id: String { name } }

    struct Battery: Decodable, Sendable { let percent: Double; let charging: Bool }

    /// Only the Mac's helper sends this. `in` is nil while something else is keeping it awake.
    struct Sleep: Decodable, Sendable { let `in`: Double?; let kept_by: [String]; let alerts: Bool }

    /// Claude or Codex, with every program it started.
    struct Agent: Decodable, Sendable, Identifiable {
        let id: String, name: String
        /// Percent of the whole computer, unlike `Proc.cpu` in `Procs`, which is of one core.
        let cpu: Double
        let rss: Double
        let n: Int
        /// Open Claude Code sessions; Codex runs all of its own in one program, so it has none to count.
        let sessions: Int
        let parts: [Proc]
    }

    let host: String
    let uptime: Double
    let load: [Double]
    let cpu: CPU
    let mem: Mem
    let disk: Disk
    let net: Net?
    let temps: [Temp]
    let gpu: [GPU]?
    let procs: Procs?
    let services: [Service]
    let vnc: [String: String]?
    let battery: Battery?
    let sleep: Sleep?
    let agents: [Agent]?

    var memUsed: Double { mem.total - mem.available }
    var memFraction: Double { mem.total > 0 ? memUsed / mem.total : 0 }
    var swapUsed: Double { mem.swap_total - mem.swap_free }
    var diskUsed: Double { disk.total - disk.free }
    var diskFraction: Double { disk.total > 0 ? diskUsed / disk.total : 0 }
    var hottest: Temp? { temps.max { $0.c < $1.c } }
}

/// Shape of GET /api/relayed/<name>: another computer, seen through a helper.
struct Relayed: Decodable, Sendable {
    /// Whether its screen answers; nil until the helper has checked.
    let screen: Bool?
    let stats: Stats?
}

/// One place that knows how to fetch and explain failures; used by the Mac app, the iOS app and the widgets.
enum StatsClient {
    struct BadResponse: Error {
        var status = 0
        var asleep = false
        var text: String { asleep ? "It isn't answering. It may be asleep, or away from the internet." : status == 403 ? "This device isn't paired with it. Run “~/.local/bin/controlroom pair” there and scan the code" : "The helper on it answered with an error" }
    }

    static func makeSession(timeout: TimeInterval = 6) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = timeout
        c.timeoutIntervalForResource = timeout * 2
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }

    static func url(base: String, path: String) -> URL? {
        URL(string: base.trimmingCharacters(in: .init(charactersIn: "/ ")) + path)
    }

    static func fetch(base: String, session: URLSession) async throws -> Stats { try await get("/api/stats", base: base, session: session) }
    static func fetch(relayed name: String, base: String, session: URLSession) async throws -> Relayed {
        try await get("/api/relayed/\(name)", base: base, session: session)
    }

    static func get<T: Decodable>(_ path: String, base: String, session: URLSession) async throws -> T {
        guard let url = url(base: base, path: path) else { throw URLError(.badURL) }
        return try decode(await session.data(from: url))
    }

    /// The header proves to the helper that the app is asking, not a web page.
    static func post<T: Decodable>(_ path: String, _ body: [String: any Sendable], base: String, session: URLSession = makeSession(timeout: 10)) async throws -> T {
        guard let url = url(base: base, path: path) else { throw URLError(.badURL) }
        var q = URLRequest(url: url)
        q.httpMethod = "POST"
        q.setValue("1", forHTTPHeaderField: "X-Control-Room")
        q.setValue("application/json", forHTTPHeaderField: "Content-Type")
        q.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try decode(await session.data(for: q))
    }

    struct Done: Decodable { let ok: Bool }

    private static func decode<T: Decodable>(_ answer: (Data, URLResponse)) throws -> T {
        let (data, resp) = answer
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw BadResponse(status: status) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func describe(_ error: Error) -> String {
        guard let e = error as? URLError else {
            return (error as? BadResponse)?.text ?? "Couldn't read stats"
        }
        switch e.code {
        case .notConnectedToInternet: return "This device is offline"
        case .timedOut: return "No answer (is Tailscale on?)"
        case .cannotFindHost, .dnsLookupFailed: return "Can't find it on the network (is Tailscale on?)"
        case .cannotConnectToHost: return "It's reachable, but its helper isn't running"
        case .badURL: return "Bad dashboard address"
        default: return e.localizedDescription
        }
    }
}

extension Double {
    var nonZero: Double? { self == 0 ? nil : self }
}

enum Fmt {
    static func bytes(_ b: Double, digits: Int = 1) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = b, i = 0
        while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
        return i < 2 ? "\(Int(v.rounded())) \(units[i])" : String(format: "%.\(digits)f %@", v, units[i])
    }
    static func rate(_ b: Double?) -> String { b.map { bytes($0) + "/s" } ?? "–" }
    static func uptime(_ s: Double) -> String {
        let d = Int(s) / 86400, h = Int(s) % 86400 / 3600, m = Int(s) % 3600 / 60
        return d > 0 ? "\(d)d \(h)h" : h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }
    static func pct(_ v: Double) -> String { "\(Int(v.rounded()))%" }
}
