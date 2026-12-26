import SwiftUI

struct SettingsView: View {
    @Environment(Monitor.self) private var monitor
    @AppStorage("baseURL") private var baseURL = ""
    @AppStorage("sshTarget") private var sshTarget = ""
    @AppStorage("interval") private var interval = 3.0
    @AppStorage("barStyle") private var barStyle = BarStyle.cpuRam.rawValue
    @State private var launchAtLogin = LoginItem.isOn
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("Menu bar") {
                Picker("Show", selection: $barStyle) {
                    ForEach(BarStyle.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Picker("Update every", selection: $interval) {
                    Text("2 seconds").tag(2.0)
                    Text("3 seconds").tag(3.0)
                    Text("5 seconds").tag(5.0)
                    Text("10 seconds").tag(10.0)
                }
                .onChange(of: interval) { monitor.start() }
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do { try LoginItem.set(on); loginError = nil }
                        catch { loginError = error.localizedDescription; launchAtLogin = LoginItem.isOn }
                    }
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
            }
            Section("Computer") {
                TextField("Address", text: $baseURL, prompt: Text("Run “~/.local/bin/controlroom address” on the computer"))
                    .onSubmit { monitor.refreshNow() }
                TextField("SSH login", text: $sshTarget, prompt: Text("Optional, like me@studio"))
                Text("Passwords are never stored here. The live views ask for your VNC password, and SSH asks in Terminal.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
