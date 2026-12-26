import AppIntents
import SwiftUI
import WidgetKit

/// The few values a widget shows, kept so a failed refresh can show the last good ones marked as old.
struct Reading: Codable, Sendable {
    var cpu: Double?
    var memUsed: Double
    var memTotal: Double
    var temp: Double?
    /// How many of the services the computer watches are running; nil when it watches none.
    var services: [Int]?
    var diskFree: Double?
    var uptime: Double?
    var at: Date

    init(_ s: Stats, at: Date) {
        cpu = s.cpu.total
        memUsed = s.memUsed
        memTotal = s.mem.total
        temp = s.hottest?.c
        services = s.services.isEmpty ? nil : [s.services.filter { $0.state == "active" }.count, s.services.count]
        diskFree = s.disk.free
        uptime = s.uptime
        self.at = at
    }
    init(cpu: Double, memUsed: Double, memTotal: Double, temp: Double, uptime: Double, at: Date) {
        self.cpu = cpu; self.memUsed = memUsed; self.memTotal = memTotal; self.temp = temp; self.uptime = uptime; self.at = at
    }

    static let sample = Reading(cpu: 12, memUsed: 3.1e9, memTotal: 7.5e9, temp: 46, uptime: 273_600, at: .now)

    private static func key(_ d: Device) -> String { "lastGoodReading.\(d.id)" }
    static func loadLast(_ d: Device) -> Reading? {
        UserDefaults.standard.data(forKey: key(d)).flatMap { try? JSONDecoder().decode(Reading.self, from: $0) }
    }
    func save(_ d: Device) { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key(d)) }

    var memFraction: Double { memTotal > 0 ? memUsed / memTotal : 0 }
    var cpuText: String { cpu.map(Fmt.pct) ?? "–" }
    /// Temperature, or free disk space on devices without readable sensors (the Mac).
    var third: (label: String, value: String) {
        if let temp { return ("Temp", "\(Int(temp.rounded()))°") }
        if let diskFree { return ("Disk free", Fmt.bytes(diskFree, digits: 0)) }
        return ("Temp", "–")
    }
    var thirdText: String { temp == nil && diskFree != nil ? "\(third.value) free" : third.value }
    var servicesDown: Bool { services.map { $0[0] < $0[1] } ?? false }
    /// Watched services when there are any, otherwise how long it has been up.
    var status: String { services.map { "\($0[0]) of \($0[1]) services" } ?? "Up \(uptime.map(Fmt.uptime) ?? "–")" }
}

struct Entry: TimelineEntry {
    let date: Date
    /// Nil before any computer is added.
    let device: Device?
    let reading: Reading?
    let old: Bool
}

/// One of the computers saved in the app.
struct DeviceChoice: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Computer"
    static let defaultQuery = Choices()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    struct Choices: EntityQuery {
        private var all: [DeviceChoice] { DeviceStore.load().map { DeviceChoice(id: $0.id, name: $0.name) } }
        func entities(for ids: [String]) async -> [DeviceChoice] { all.filter { ids.contains($0.id) } }
        func suggestedEntities() async -> [DeviceChoice] { all }
        func defaultResult() async -> DeviceChoice? { all.first }
    }
}

struct ChooseDevice: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose Computer"
    static let description = IntentDescription("Pick which computer this widget shows.")
    @Parameter(title: "Computer") var device: DeviceChoice?

    /// The first computer until one is picked, or when the picked one was removed.
    var chosen: Device? {
        let all = DeviceStore.load()
        return all.first { $0.id == device?.id } ?? all.first
    }
}

struct Provider: AppIntentTimelineProvider {
    /// iOS decides when widgets really refresh; this is only what we ask for.
    private static let refresh: TimeInterval = 15 * 60
    /// If iOS skips refreshes, the widget marks its own numbers as old after this long.
    private static let oldAfter: TimeInterval = 40 * 60

    func placeholder(in context: Context) -> Entry { Entry(date: .now, device: DeviceStore.load().first, reading: .sample, old: false) }

    func snapshot(for choice: ChooseDevice, in context: Context) async -> Entry {
        let d = choice.chosen
        if context.isPreview { return Entry(date: .now, device: d, reading: .sample, old: false) }
        return await Self.load(d)[0]
    }

    func timeline(for choice: ChooseDevice, in context: Context) async -> Timeline<Entry> {
        Timeline(entries: await Self.load(choice.chosen), policy: .after(.now + Self.refresh))
    }

    private static func load(_ d: Device?) async -> [Entry] {
        guard let d else { return [Entry(date: .now, device: nil, reading: nil, old: false)] }
        do {
            let session = StatsClient.makeSession(timeout: 8)
            let s: Stats
            if let name = d.relayed {
                guard let r = try await StatsClient.fetch(relayed: name, base: d.baseURL, session: session).stats else { throw StatsClient.BadResponse(asleep: true) }
                s = r
            } else { s = try await StatsClient.fetch(base: d.baseURL, session: session) }
            let now = Date.now
            let r = Reading(s, at: now)
            r.save(d)
            return [Entry(date: now, device: d, reading: r, old: false),
                    Entry(date: now + oldAfter, device: d, reading: r, old: true)]
        } catch {
            return [Entry(date: .now, device: d, reading: Reading.loadLast(d), old: true)]
        }
    }
}

struct WidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry
    private var name: String { entry.device?.name ?? "Computer" }
    private var icon: String { entry.device?.icon ?? "desktopcomputer" }

    var body: some View {
        content
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .widgetURL(URL(string: "controlroom://\(entry.device?.id ?? "home")"))
            .containerBackground(for: .widget) { Color(.systemBackground) }
    }

    @ViewBuilder
    private var content: some View {
        if let r = entry.reading {
            switch family {
            case .accessoryCircular: circular(r)
            case .accessoryRectangular: rectangular(r)
            case .accessoryInline: inline(r)
            case .systemMedium: medium(r)
            default: small(r)
            }
        } else {
            unreachable
        }
    }

    // MARK: Home Screen

    private func small(_ r: Reading) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            title
            Spacer(minLength: 0)
            row("CPU", r.cpuText)
            row("RAM", Fmt.bytes(r.memUsed))
            row(r.third.label, r.third.value)
            status(r)
            Spacer(minLength: 0)
            updated(r)
        }
        .opacity(entry.old ? 0.65 : 1)
    }

    private func medium(_ r: Reading) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { title; Spacer(); updated(r) }
            Spacer(minLength: 0)
            HStack(spacing: 14) {
                block("CPU", r.cpuText, r.cpu.map { $0 / 100 }, .blue)
                block("RAM", Fmt.bytes(r.memUsed), r.memFraction, .green)
                block(r.third.label, r.third.value, nil, .orange)
            }
            Spacer(minLength: 0)
            status(r)
        }
        .opacity(entry.old ? 0.65 : 1)
    }

    private var title: some View {
        Label(name, systemImage: icon).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.semibold).monospacedDigit()
        }
        .font(.subheadline)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private func block(_ label: String, _ value: String, _ fraction: Double?, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.title3, design: .rounded).weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            // keep the row aligned when a value has no bar
            ProgressView(value: min(1, max(0, fraction ?? 0))).tint(tint).opacity(fraction == nil ? 0 : 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func status(_ r: Reading) -> some View {
        HStack(spacing: 5) {
            if r.services != nil { Circle().fill(r.servicesDown ? .red : .green).frame(width: 7, height: 7) }
            Text(r.status).foregroundStyle(.secondary)
        }
        .font(.caption).lineLimit(1).minimumScaleFactor(0.7)
    }

    private func updated(_ r: Reading) -> some View {
        Text("\(entry.old ? "Old · " : "")\(stamp(r.at))")
            .font(.caption2)
            .foregroundStyle(entry.old ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    /// Time today, weekday and time within the last days, otherwise the date.
    private func stamp(_ d: Date) -> String {
        if Calendar.current.isDate(d, inSameDayAs: entry.date) { return d.formatted(date: .omitted, time: .shortened) }
        return entry.date.timeIntervalSince(d) < 6 * 86400
            ? d.formatted(.dateTime.weekday(.abbreviated).hour().minute())
            : d.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    // MARK: Lock Screen

    @ViewBuilder
    private func circular(_ r: Reading) -> some View {
        if entry.old {
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    HStack(spacing: 2) { Image(systemName: icon); Text("OLD") }.font(.caption2.weight(.bold))
                    Text("CPU \(r.cpuText)").font(.caption2)
                    Text(stamp(r.at)).font(.caption2)
                }
                .lineLimit(1).minimumScaleFactor(0.5).padding(4)
            }
            .accessibilityElement(children: .combine)
        } else {
            circularGauge(r)
        }
    }

    private func circularGauge(_ r: Reading) -> some View {
        Gauge(value: min(100, max(0, r.cpu ?? 0)), in: 0...100) {
            Image(systemName: icon)
        } currentValueLabel: {
            Text(r.cpu.map { "\(Int($0.rounded()))" } ?? "–")
        }
        .gaugeStyle(.accessoryCircular)
        .accessibilityLabel("\(name) CPU \(r.cpuText), updated \(stamp(r.at))")
    }

    private func rectangular(_ r: Reading) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("\(name) CPU \(r.cpuText) · \(r.thirdText)").font(.headline).widgetAccentable()
            Text("RAM \(Fmt.bytes(r.memUsed))")
            Text("\(r.status) · \(entry.old ? "old " : "")\(stamp(r.at))").font(.caption2)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ r: Reading) -> some View {
        entry.old
            ? Text("\(name) old, \(stamp(r.at)) · CPU \(r.cpuText)")
            : Text("\(name) CPU \(r.cpuText) · \(Fmt.bytes(r.memUsed))")
    }

    @ViewBuilder
    private var unreachable: some View {
        switch family {
        case .accessoryCircular: Image(systemName: "wifi.exclamationmark").font(.title2)
        case .accessoryInline: Text(entry.device == nil ? "Open Control Room" : "\(name) unreachable")
        case .accessoryRectangular: Text(entry.device == nil ? "Add a computer in Control Room" : "Can't reach \(name). Tailscale on?").font(.caption)
        default:
            VStack(alignment: .leading, spacing: 6) {
                title
                Spacer(minLength: 0)
                Text(entry.device == nil ? "No computers yet" : "Can't reach \(name)").font(.subheadline.weight(.semibold))
                Text(entry.device?.offlineHint ?? "Open Control Room to add one.").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

@main
struct ControlRoomWidgets: Widget {
    var body: some WidgetConfiguration {
        // the first version's name, kept so widgets already on a Home Screen survive
        AppIntentConfiguration(kind: "ThinkStationStats", intent: ChooseDevice.self, provider: Provider()) { WidgetView(entry: $0) }
            .configurationDisplayName("Computer Stats")
            .description("CPU, RAM and more for one of your computers. Refreshes about every 15 minutes, not live.")
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}
