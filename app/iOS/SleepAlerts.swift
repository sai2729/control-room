import SwiftUI
import UserNotifications

/// A Mac's helper sends an alert five minutes before the Mac sleeps, if push alerts are set up. Its buttons work without opening the app.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private nonisolated static let keep = "KEEP_AWAKE", ignore = "LET_SLEEP"

    func application(_ app: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(identifier: "MAC_SLEEP", actions: [
            UNNotificationAction(identifier: Self.keep, title: "Keep Awake 2 Hours", icon: .init(systemImageName: "cup.and.saucer")),
            UNNotificationAction(identifier: Self.ignore, title: "Let It Sleep", icon: .init(systemImageName: "moon.zzz")),
        ], intentIdentifiers: [])])
        return true
    }

    /// Every time the app opens: the token can change, and the Mac may not have been reachable last time.
    static func register() async {
        guard !MacControl.macs.isEmpty else { return }
        guard (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }

    func application(_ app: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        let body: [String: any Sendable] = ["device": UIDevice.current.identifierForVendor?.uuidString ?? "unknown-device",
                                   "token": token.map { String(format: "%02x", $0) }.joined(), "name": UIDevice.current.model]
        for m in MacControl.macs { Task { let _: StatsClient.Done? = try? await StatsClient.post("/api/push/register", body, base: m.baseURL) } }
    }

    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    // not the async form: that calls UIKit's completion handler off the main thread, which can crash the app
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                            withCompletionHandler done: @escaping @Sendable () -> Void) {
        let keep = r.actionIdentifier == Self.keep
        let id = r.notification.request.content.userInfo["device"] as? String
        Task { @MainActor in
            if keep { await Self.keepAwake(id) }
            done()
        }
    }

    private static func keepAwake(_ id: String?) async {
        let macs = MacControl.macs
        let mac = macs.first { $0.id == id } ?? (id == nil || macs.first?.id == "mac" ? macs.first : nil)        // "mac": saved by the first version
        let note = UNMutableNotificationContent()
        do {
            guard let mac else { throw URLError(.cannotFindHost) }
            try await MacControl.keepAwake(mac.baseURL)
            note.title = "\(mac.name) will stay awake for 2 more hours"
        } catch {
            note.title = mac.map { "Couldn't reach \($0.name)" } ?? "That Mac is no longer in Control Room"
            if mac != nil { note.body = "\(StatsClient.describe(error)). Open Control Room to try again." }
            note.sound = .default
        }
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "keep-result", content: note, trigger: nil))
    }
}

enum MacControl {
    static var macs: [Device] { DeviceStore.load().filter { $0.isMac && $0.relayed == nil } }

    static func keepAwake(_ base: String) async throws { let _: StatsClient.Done = try await StatsClient.post("/api/awake", ["hours": 2], base: base) }
}

/// When the Mac will sleep, with a button to put it off.
struct SleepCard: View {
    @Environment(Monitor.self) private var monitor
    let sleep: Stats.Sleep
    @State private var busy = false
    @State private var failed: String?

    var body: some View {
        Card("Sleep", icon: "moon.zzz") {
            if let s = sleep.in {
                BigValue(s < 60 ? "Under 1m" : Fmt.uptime(s), note: "until it sleeps, if not used")
            } else {
                BigValue("Awake", note: sleep.kept_by.isEmpty ? "" : "kept on by \(sleep.kept_by.joined(separator: ", "))")
            }
            Button {
                busy = true
                Task {
                    do { try await MacControl.keepAwake(monitor.baseURL); failed = nil } catch { failed = StatsClient.describe(error) }
                    busy = false
                    monitor.refreshNow()
                }
            } label: {
                Label("Keep awake for 2 hours", systemImage: "cup.and.saucer").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(busy)
            if let failed { Text(failed).font(.footnote).foregroundStyle(.red) }
            if !sleep.alerts { Text("Alerts aren't set up on the Mac yet").font(.footnote).foregroundStyle(.secondary) }
        }
    }
}
