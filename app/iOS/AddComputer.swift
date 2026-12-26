import AVFoundation
import SwiftUI
import VisionKit

/// The + button: run a command on the new computer, scan the code it shows, done.
struct AddComputer: View {
    @Environment(Fleet.self) private var fleet
    @Environment(\.dismiss) private var dismiss
    /// Set when the code was scanned with the Camera app.
    @State var link: PairLink?
    @State private var scanning = false
    @State private var pasted = ""
    @State private var copied = false
    @State private var busy = false
    @State private var problem: String?
    @State private var attempt: Attempt?

    /// Outlives the sheet, so Cancel also counts for an answer that comes later.
    @MainActor private final class Attempt { var cancelled = false }

    /// owner/name on GitHub, from Config/Shared.xcconfig
    private static let repo = (Bundle.main.object(forInfoDictionaryKey: "SetupRepo") as? String) ?? ""
    private static let command = repo.isEmpty ? "./helper/install.sh"
        : "curl -fsSL https://raw.githubusercontent.com/\(repo)/main/helper/install.sh | CONTROL_ROOM_REPO=\(repo) bash"

    var body: some View {
        NavigationStack {
            Form {
                if let link { confirm(link) } else { steps }
            }
            .navigationTitle(link == nil ? "Add a Computer" : "Add This Computer?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { attempt?.cancelled = true; dismiss() } } }
            .sheet(isPresented: $scanning) { Scanner { found($0) } }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(busy)
    }

    @ViewBuilder private var steps: some View {
        Section {
            Text("Install Tailscale on the Mac or Linux computer and sign in with the same account as on this \(UIDevice.current.model).")
            Link("Get Tailscale", destination: URL(string: "https://tailscale.com/download")!)
        } header: { Text("1. Connect it") }
        Section {
            Text(Self.command).font(.callout.monospaced()).textSelection(.enabled)
            HStack {
                Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = Self.command
                    copied = true
                }
                Spacer()
                ShareLink(item: Self.command) { Label("Send", systemImage: "square.and.arrow.up") }
            }
            .buttonStyle(.borderless)
        } header: { Text("2. Set it up") } footer: {
            Text(Self.repo.isEmpty ? "In Terminal on that computer, from the Control Room folder. It ends by showing a QR code."
                 : "Run this in Terminal on that computer. It ends by showing a QR code.")
        }
        Section {
            if DataScannerViewController.isSupported {
                Button("Scan QR Code", systemImage: "qrcode.viewfinder") { problem = nil; scanning = true }
            }
            TextField("Or paste the link shown under the code", text: $pasted)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .onChange(of: pasted) { if !pasted.isEmpty { found(pasted) } }
            if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
        } header: { Text("3. Scan its code") } footer: {
            Text("Already set up? Run “~/.local/bin/controlroom pair” on it to show a new code.")
        }
    }

    @ViewBuilder private func confirm(_ link: PairLink) -> some View {
        Section {
            LabeledContent("Computer", value: link.shortName)
            LabeledContent("Address", value: link.host).font(.footnote)
        } footer: {
            Text("Only add a computer you set up yourself. Opening its screen or terminal still asks for that computer's password.")
        }
        Section {
            Button {
                add(link)
            } label: {
                HStack { Text(busy ? "Adding…" : "Add"); if busy { Spacer(); ProgressView() } }
            }
            .disabled(busy)
            if let problem {
                Text(problem).font(.footnote).foregroundStyle(.red)
                Button("Use Another Code") { self.link = nil; self.problem = nil; pasted = "" }.disabled(busy)
            }
        }
    }

    private func found(_ text: String) {
        scanning = false
        if let l = PairLink(text: text) { link = l; problem = nil } else { problem = "That isn't a Control Room code." }
    }

    private func add(_ link: PairLink) {
        busy = true
        problem = nil
        let now = Attempt()
        attempt = now
        let previous = fleet.attempts[link.host]
        fleet.attempts[link.host] = Task {
            await previous?.value
            do {
                let new = try await link.pair()
                guard !now.cancelled else {
                    // it may have been in the list all along; then it stays paired
                    if !fleet.devices.contains(where: { $0.relayed == nil && ($0.id == new.id || $0.baseURL == new.baseURL) }) {
                        let _: StatsClient.Done? = try? await StatsClient.post("/api/unpair", [:], base: new.baseURL)
                    }
                    return
                }
                fleet.add(new)
                dismiss()
            } catch let e as StatsClient.BadResponse where e.status == 403 {
                problem = "This code has expired or was replaced. Run “~/.local/bin/controlroom pair” on the computer for a new one."
            } catch {
                problem = StatsClient.describe(error) + ". Check that Tailscale is on here and on the computer, then try again."
            }
            busy = false
        }
    }
}

private struct Scanner: View {
    @Environment(\.dismiss) private var dismiss
    let found: (String) -> Void
    @State private var asked = false

    var body: some View {
        NavigationStack {
            Group {
                if !asked {
                    ProgressView()
                } else if DataScannerViewController.isAvailable {
                    Camera(found: found).ignoresSafeArea()
                        .overlay(alignment: .bottom) {
                            Text("Point at the code on the computer's screen").font(.callout.weight(.medium))
                                .padding(.horizontal, 16).padding(.vertical, 10).background(.ultraThinMaterial, in: Capsule()).padding(24)
                        }
                } else {
                    ContentUnavailableView {
                        Label("No Camera Access", systemImage: "camera")
                    } description: {
                        Text("Allow the camera in Settings, scan with the Camera app instead, or paste the link.")
                    } actions: {
                        Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
                    }
                }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            // iOS asks the first time only
            .task { _ = await AVCaptureDevice.requestAccess(for: .video); asked = true }
        }
    }

    private struct Camera: UIViewControllerRepresentable {
        let found: (String) -> Void
        func makeCoordinator() -> Coordinator { Coordinator(found) }
        func makeUIViewController(context: Context) -> DataScannerViewController {
            let v = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
            v.delegate = context.coordinator
            try? v.startScanning()
            return v
        }
        func updateUIViewController(_ v: DataScannerViewController, context: Context) {}
        static func dismantleUIViewController(_ v: DataScannerViewController, coordinator: Coordinator) { v.stopScanning() }

        final class Coordinator: NSObject, DataScannerViewControllerDelegate {
            let found: (String) -> Void
            private var done = false
            init(_ f: @escaping (String) -> Void) { found = f }
            func dataScanner(_ s: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
                for case .barcode(let b) in items {
                    // other codes in view are ignored
                    guard !done, let t = b.payloadStringValue, PairLink(text: t) != nil else { continue }
                    done = true
                    found(t)
                }
            }
        }
    }
}
