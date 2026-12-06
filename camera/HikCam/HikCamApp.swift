import AppKit
import SwiftUI
import SystemExtensions

@main
struct HikCamApp: App {
    var body: some Scene {
        WindowGroup("HikCam") {
            ContentView()
        }
        .windowResizability(.contentSize)
    }
}

let extensionID = "org.hikmikro.HikCam.Extension"

@MainActor
final class ExtensionManager: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {
    @Published var status = "Not installed yet (or unknown)."

    func install() {
        guard Bundle.main.bundlePath.hasPrefix("/Applications/") else {
            status = "Move HikCam.app to /Applications first; macOS only installs camera extensions from there."
            return
        }
        status = "Requesting activation…"
        submit(.activationRequest(forExtensionWithIdentifier: extensionID, queue: .main))
    }

    func uninstall() {
        status = "Requesting removal…"
        submit(.deactivationRequest(forExtensionWithIdentifier: extensionID, queue: .main))
    }

    private func submit(_ request: OSSystemExtensionRequest) {
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    nonisolated func request(_ request: OSSystemExtensionRequest,
                             actionForReplacingExtension existing: OSSystemExtensionProperties,
                             withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }

    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        Task { @MainActor in
            self.status = "Approve it in System Settings → General → Login Items & Extensions → Camera Extensions."
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest,
                             didFinishWithResult result: OSSystemExtensionRequest.Result) {
        Task { @MainActor in
            self.status = result == .completed
                ? "Done. \"HIKMICRO E02\" is available as a camera (restart apps that were already open)."
                : "Done; a reboot is needed to finish."
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        Task { @MainActor in
            self.status = "Failed: \(error.localizedDescription)"
        }
    }
}

/// Polls hikstream's snapshot endpoint so the user can see whether frames arrive.
@MainActor
final class StreamProbe: ObservableObject {
    @Published var image: NSImage?
    @Published var online = false
    private var timer: Timer?

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { await self?.poll() }
        }
    }

    private func poll() async {
        let url = URL(string: "http://127.0.0.1:8765/snapshot.jpg")!
        do {
            let (data, resp) = try await URLSession.shared.data(from: url)
            if (resp as? HTTPURLResponse)?.statusCode == 200, let img = NSImage(data: data) {
                image = img
                online = true
                return
            }
        } catch {}
        online = false
    }
}

struct ContentView: View {
    @StateObject private var manager = ExtensionManager()
    @StateObject private var probe = StreamProbe()

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Rectangle().fill(.black)
                if let img = probe.image, probe.online {
                    Image(nsImage: img).resizable().interpolation(.none).aspectRatio(contentMode: .fit)
                } else {
                    Text("hikstream not reachable on localhost:8765\nRun: sudo hikstream  (or make install-daemon)")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .padding()
                }
            }
            .frame(width: 300, height: 400)

            Label(probe.online ? "hikstream running" : "hikstream offline",
                  systemImage: probe.online ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundStyle(probe.online ? .green : .orange)

            HStack {
                Button("Install Camera Extension") { manager.install() }
                    .keyboardShortcut(.defaultAction)
                Button("Uninstall") { manager.uninstall() }
            }
            Text(manager.status)
                .font(.callout)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .onAppear { probe.start() }
    }
}
