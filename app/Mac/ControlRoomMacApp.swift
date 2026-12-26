import SwiftUI
import AppKit
import ServiceManagement

@main
struct ControlRoomMacApp: App {
    @State private var monitor = Monitor()
    @AppStorage("barStyle") private var barStyle = BarStyle.cpuRam.rawValue

    init() {
        // `"Control Room" --snapshot <file.png>`: render the menu panel to a PNG and quit (for checking the layout)
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            let path = args[i + 1]
            let m = monitor
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(8))
                for scheme in [ColorScheme.dark, .light] {
                    let r = ImageRenderer(content: MenuPanel().environment(m).environment(\.colorScheme, scheme)
                        .background(scheme == .dark ? Color(white: 0.16) : Color(white: 0.96)))
                    r.scale = 2
                    if let img = r.nsImage, let tiff = img.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: path.replacingOccurrences(of: ".png", with: "-\(scheme == .dark ? "dark" : "light").png")))
                    }
                }
                NSApp.terminate(nil)
            }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuPanel()
                .environment(monitor)
        } label: {
            BarLabel(style: BarStyle(rawValue: barStyle) ?? .cpuRam)
                .environment(monitor)
        }
        .menuBarExtraStyle(.window)

        WindowGroup("Control Room", id: "web", for: String.self) { $view in
            WebScreen(view: view ?? "stats")
                .environment(monitor)
        }
        .defaultSize(width: 1300, height: 850)

        Settings {
            SettingsView()
                .environment(monitor)
        }
    }
}

enum BarStyle: String, CaseIterable, Identifiable {
    case cpuRam, cpu, icon
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cpuRam: "CPU and RAM"
        case .cpu: "CPU only"
        case .icon: "Icon only"
        }
    }
}

struct BarLabel: View {
    @Environment(Monitor.self) private var monitor
    let style: BarStyle

    var body: some View {
        if !monitor.online && monitor.lastError != nil {
            Image(systemName: "desktopcomputer.trianglebadge.exclamationmark")
        } else if monitor.online, let s = monitor.stats, style != .icon {
            let cpu = s.cpu.total.map(Fmt.pct) ?? "–"
            let ram = Fmt.bytes(s.memUsed, digits: 1).replacingOccurrences(of: " GB", with: "G")
            Text("\(Image(systemName: "desktopcomputer")) \(style == .cpu ? cpu : "\(cpu) · \(ram)")")
                .monospacedDigit()
        } else {
            Image(systemName: "desktopcomputer")
        }
    }
}

enum Actions {
    @MainActor static func openSSH() {
        guard let target = UserDefaults.standard.string(forKey: "sshTarget"), !target.isEmpty else { return }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Control Room", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("SSH.command")
        // a .command file opens in Terminal without needing Automation permission
        let safe = target.replacingOccurrences(of: "'", with: "")
        let script = "#!/bin/zsh\nclear\necho 'Connecting to \(safe)…'\nexec ssh '\(safe)'\n"
        try? script.write(to: file, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    @MainActor static func openInBrowser(_ view: String, base: String) {
        if let url = StatsClient.url(base: base, path: "/?v=\(view)") {
            NSWorkspace.shared.open(url)
        }
    }
}

enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}
