// Main screen: camera and format pickers, live preview, status line,
// snapshot, and the "no frames" diagnostic.
// SPDX-License-Identifier: Apache-2.0

import AVFoundation
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var camera: CameraModel
    @AppStorage("pixelated") private var pixelated = true

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                content
                statusBar
            }
            .background(Color.black)
            .navigationTitle("HIK-iPad")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
        .task { await camera.requestAccessAndDiscover() }
        .overlay(alignment: .bottom) { toastView }
    }

    // MARK: Main area

    @ViewBuilder private var content: some View {
        switch camera.cameraAccess {
        case .denied, .restricted:
            message(icon: "video.slash",
                    title: "No camera access",
                    text: "Allow camera access for HIK-iPad in Settings → Privacy & Security → Camera. iPadOS treats USB cameras like the built-in ones.")
        default:
            if camera.devices.isEmpty {
                message(icon: "cable.connector",
                        title: "Connect the thermal camera",
                        text: "On the HIKMICRO E02, set the USB mode to UVC, then connect it to the iPad with a USB-C cable. External cameras need iPadOS 17 and an iPad with USB-C.")
            } else {
                ZStack(alignment: .top) {
                    PreviewView(camera: camera, pixelated: pixelated)
                        .ignoresSafeArea(edges: .horizontal)
                    VStack(spacing: 12) {
                        if let error = camera.sessionError { banner(error, color: .red) }
                        if let diag = camera.noFramesDiagnostic { banner(diag, color: .orange) }
                        if let report = camera.formatScanReport { reportView(report) }
                    }
                    .padding()
                }
            }
        }
    }

    private func message(icon: String, title: String, text: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: icon).font(.system(size: 56)).foregroundStyle(.orange)
            Text(title).font(.title2.bold())
            Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 480)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func banner(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.callout)
            .padding(12)
            .frame(maxWidth: 640, alignment: .leading)
            .background(color.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
    }

    private func reportView(_ report: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Format test").font(.headline)
                Spacer()
                ShareLink(item: report) { Image(systemName: "square.and.arrow.up") }
            }
            ScrollView { Text(report).font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(maxHeight: 260)
        }
        .padding(12)
        .frame(maxWidth: 640)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: Status line

    private var statusBar: some View {
        HStack(spacing: 16) {
            Circle().fill(camera.framesReceived > 0 && camera.fps > 0 ? .green : (camera.isRunning ? .orange : .gray))
                .frame(width: 10, height: 10)
            Text(camera.selectedDevice?.localizedName ?? "No camera")
            Text(camera.frameSize)
            Text(String(format: "%.0f fps", camera.fps))
            Text("\(camera.framesReceived) frames")
            if camera.framesDropped > 0 { Text("\(camera.framesDropped) dropped").foregroundStyle(.orange) }
            if camera.isRecording {
                Text(String(format: "● REC %d:%02d", camera.recordingSeconds / 60, camera.recordingSeconds % 60))
                    .foregroundStyle(.red).bold()
            }
            Spacer()
        }
        .font(.footnote.monospacedDigit())
        .lineLimit(1)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(Color(white: 0.1))
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            Menu {
                ForEach(camera.devices, id: \.uniqueID) { device in
                    Button {
                        camera.select(device: device)
                    } label: {
                        if device.uniqueID == camera.selectedDeviceID {
                            Label(device.localizedName, systemImage: "checkmark")
                        } else {
                            Text(device.localizedName)
                        }
                    }
                }
            } label: {
                Label("Camera", systemImage: "video")
            }
            .disabled(camera.devices.isEmpty)

            Menu {
                ForEach(Array(camera.formats.enumerated()), id: \.offset) { index, format in
                    Button {
                        camera.select(formatIndex: index)
                    } label: {
                        if index == camera.selectedFormatIndex {
                            Label(CameraModel.describe(format), systemImage: "checkmark")
                        } else {
                            Text(CameraModel.describe(format))
                        }
                    }
                }
                Divider()
                Button("Test all formats") { Task { await camera.scanAllFormats() } }
            } label: {
                Label("Format", systemImage: "slider.horizontal.3")
            }
            .disabled(camera.formats.isEmpty || camera.isScanningFormats)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if camera.isScanningFormats { ProgressView() }
            Menu {
                Toggle(isOn: $camera.fixBlocks) { Label("Fix block order", systemImage: "square.grid.3x3.square") }
                Toggle(isOn: $pixelated) { Label("Sharp pixels (no smoothing)", systemImage: "square.grid.3x3") }
                Divider()
                Button { camera.restart() } label: { Label("Restart camera", systemImage: "arrow.clockwise") }
                    .disabled(camera.selectedDevice == nil)
            } label: {
                Label("View", systemImage: "eye")
            }
            Button { camera.rotate() } label: { Label("Rotate", systemImage: "rotate.right") }
                .disabled(camera.isRecording)
            Button { camera.toggleRecording() } label: {
                Label(camera.isRecording ? "Stop recording" : "Record video",
                      systemImage: camera.isRecording ? "stop.circle.fill" : "record.circle")
            }
            .tint(camera.isRecording ? .red : nil)
            .disabled(camera.framesReceived == 0 && !camera.isRecording)
            Button { camera.snapshot() } label: { Label("Snapshot", systemImage: "camera") }
                .disabled(camera.framesReceived == 0)
        }
    }

    @ViewBuilder private var toastView: some View {
        if let toast = camera.toast {
            Text(toast)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.bottom, 60)
                .task {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    camera.toast = nil
                }
        }
    }
}
