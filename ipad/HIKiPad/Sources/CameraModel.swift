// Finds external (USB) cameras, runs the capture session, counts frames and
// explains clearly when the system delivers none.
// SPDX-License-Identifier: Apache-2.0

@preconcurrency import AVFoundation
@preconcurrency import Photos
import UIKit

// Published state is only touched on the main thread; the frame counters
// written by the video queue are guarded by `lock`.
final class CameraModel: NSObject, ObservableObject, @unchecked Sendable {

    // MARK: Published state for the UI

    @Published private(set) var cameraAccess: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @Published private(set) var devices: [AVCaptureDevice] = []
    @Published private(set) var selectedDeviceID: String?
    @Published private(set) var formats: [AVCaptureDevice.Format] = []
    @Published private(set) var selectedFormatIndex: Int?
    @Published private(set) var isRunning = false

    @Published private(set) var framesReceived = 0
    @Published private(set) var framesDropped = 0
    @Published private(set) var lastDropReason: String?
    @Published private(set) var fps: Double = 0
    @Published private(set) var frameSize = "–"
    @Published private(set) var sessionError: String?
    @Published private(set) var noFramesDiagnostic: String?
    @Published private(set) var formatScanReport: String?
    @Published private(set) var isScanningFormats = false
    @Published var toast: String?
    /// Put the camera's 16×16 JPEG blocks back in place (see `BlockFixer`).
    @Published var fixBlocks = true {
        didSet { lock.lock(); counterFixBlocks = fixBlocks; lock.unlock() }
    }

    /// Quarter turns clockwise (0–3) applied to display, snapshots and videos.
    @Published private(set) var quarterTurns = UserDefaults.standard.integer(forKey: "quarterTurns") % 4 {
        didSet {
            UserDefaults.standard.set(quarterTurns, forKey: "quarterTurns")
            lock.lock(); counterTurns = quarterTurns; lock.unlock()
        }
    }
    @Published private(set) var isRecording = false
    @Published private(set) var recordingSeconds = 0

    /// The layer PreviewView draws into; only touched on the main thread.
    weak var frameLayer: CALayer?

    /// Seconds after starting without a single frame before the diagnostic is shown.
    static let noFrameTimeout: TimeInterval = 5

    let session = AVCaptureSession()

    // MARK: Private

    private let sessionQueue = DispatchQueue(label: "hikipad.session")
    private let videoQueue = DispatchQueue(label: "hikipad.video")
    private let output = AVCaptureVideoDataOutput()
    private var input: AVCaptureDeviceInput?
    private var discovery: AVCaptureDevice.DiscoverySession?
    private var devicesObservation: NSKeyValueObservation?
    private var tick: Timer?
    private var startedAt: Date?
    private var lastTickFrames = 0
    private var lastTickDate = Date()

    // Written on videoQueue, read on main: guarded by `lock`.
    private let lock = NSLock()
    private var counterFrames = 0
    private var counterDropped = 0
    private var counterDropReason: String?
    private var counterSize = CGSize.zero
    private var latestImage: CGImage?
    private var counterFixBlocks = true
    private let blockFixer = BlockFixer()   // used on videoQueue only
    private var counterTurns = 0
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private var recorder: Recorder?          // videoQueue only
    private var recordingStart: Date?

    var selectedDevice: AVCaptureDevice? {
        devices.first { $0.uniqueID == selectedDeviceID }
    }

    // MARK: Lifecycle

    override init() {
        super.init()
        counterTurns = quarterTurns
        output.alwaysDiscardsLateVideoFrames = true
        // The decoder's own YUV 4:2:0, so blocks are fixed before any RGB conversion.
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        output.setSampleBufferDelegate(self, queue: videoQueue)

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(runtimeError(_:)),
                       name: AVCaptureSession.runtimeErrorNotification, object: session)
        nc.addObserver(self, selector: #selector(interrupted(_:)),
                       name: AVCaptureSession.wasInterruptedNotification, object: session)
    }

    @MainActor
    func requestAccessAndDiscover() async {
        if cameraAccess == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
            cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
        }
        guard cameraAccess == .authorized else { return }
        startDiscovery()
    }

    @MainActor
    private func startDiscovery() {
        guard discovery == nil else { return }
        // .external = USB (UVC) cameras on iPadOS 17+. The built-in cameras are
        // left out on purpose: this app is only for the E02.
        let d = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified)
        discovery = d
        devicesObservation = d.observe(\.devices, options: [.initial, .new]) { [weak self] session, _ in
            let list = session.devices
            DispatchQueue.main.async { self?.devicesChanged(list) }
        }
        tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.onTick() }   // scheduled on the main run loop
        }
    }

    @MainActor
    private func devicesChanged(_ list: [AVCaptureDevice]) {
        devices = list
        if let id = selectedDeviceID, !list.contains(where: { $0.uniqueID == id }) {
            stop()
            selectedDeviceID = nil
            formats = []
            selectedFormatIndex = nil
            toast = "Camera disconnected"
        }
        if selectedDeviceID == nil, let first = list.first {
            select(device: first)
        }
    }

    // MARK: Selection

    @MainActor
    func select(device: AVCaptureDevice) {
        selectedDeviceID = device.uniqueID
        formats = device.formats
        // 320×240 is the format whose frames iPadOS decodes (as scrambled
        // blocks that BlockFixer can put back); prefer it.
        // Full-range 420f first: that is the variant tested to deliver frames.
        let is320x240: (AVCaptureDevice.Format) -> Bool = { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return d.width == Int32(BlockFixer.scrambledWidth) && d.height == Int32(BlockFixer.scrambledHeight)
        }
        let preferred = device.formats.firstIndex { is320x240($0) && CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange }
            ?? device.formats.firstIndex(where: is320x240)
        selectedFormatIndex = preferred ?? device.formats.firstIndex(of: device.activeFormat)
        start(device: device, formatIndex: preferred)
    }

    @MainActor
    func select(formatIndex: Int) {
        guard let device = selectedDevice else { return }
        start(device: device, formatIndex: formatIndex)
    }

    @MainActor
    func restart() {
        guard let device = selectedDevice else { return }
        start(device: device, formatIndex: selectedFormatIndex)
    }

    @MainActor
    private func start(device: AVCaptureDevice, formatIndex: Int?) {
        resetCounters()
        sessionError = nil
        noFramesDiagnostic = nil
        startedAt = Date()
        isRunning = true
        if let formatIndex { selectedFormatIndex = formatIndex }

        let session = self.session
        let output = self.output
        sessionQueue.async { [weak self] in
            session.beginConfiguration()
            // Remove whatever is attached now (not a remembered input: quick
            // switches used to leave one behind and fail with "can't use").
            for old in session.inputs { session.removeInput(old) }
            var newInput: AVCaptureDeviceInput?
            var failure: String?
            do {
                let i = try AVCaptureDeviceInput(device: device)
                if session.canAddInput(i) { session.addInput(i); newInput = i } else { failure = "The session can't use this camera." }
            } catch {
                failure = "Can't open the camera: \(error.localizedDescription)"
            }
            if !session.outputs.contains(output), session.canAddOutput(output) {
                session.addOutput(output)
            }
            if let formatIndex, formatIndex < device.formats.count {
                do {
                    try device.lockForConfiguration()
                    device.activeFormat = device.formats[formatIndex]
                    device.unlockForConfiguration()
                } catch {
                    failure = "Can't select that format: \(error.localizedDescription)"
                }
            }
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
            DispatchQueue.main.async {
                self?.input = newInput
                if let failure { self?.sessionError = failure }
            }
        }
    }

    @MainActor
    func stop() {
        if isRecording { stopRecording() }
        isRunning = false
        startedAt = nil
        let session = self.session
        sessionQueue.async { if session.isRunning { session.stopRunning() } }
    }

    // MARK: Counters, fps and the "no frames" diagnostic

    private func resetCounters() {
        lock.lock()
        counterFrames = 0; counterDropped = 0; counterDropReason = nil
        counterSize = .zero; latestImage = nil
        lock.unlock()
        framesReceived = 0; framesDropped = 0; lastDropReason = nil
        fps = 0; frameSize = "–"
        lastTickFrames = 0; lastTickDate = Date()
    }

    @MainActor
    private func onTick() {
        lock.lock()
        let frames = counterFrames, dropped = counterDropped
        let reason = counterDropReason, size = counterSize
        lock.unlock()

        let now = Date()
        let dt = now.timeIntervalSince(lastTickDate)
        if dt > 0 { fps = Double(frames - lastTickFrames) / dt }
        lastTickFrames = frames; lastTickDate = now
        framesReceived = frames; framesDropped = dropped; lastDropReason = reason
        if size != .zero { frameSize = "\(Int(size.width))×\(Int(size.height))" }
        if let recordingStart { recordingSeconds = Int(now.timeIntervalSince(recordingStart)) }

        if isRunning, frames == 0, let startedAt, now.timeIntervalSince(startedAt) >= Self.noFrameTimeout {
            noFramesDiagnostic = Self.diagnosticText(dropped: dropped, reason: reason)
        } else if frames > 0 {
            noFramesDiagnostic = nil
        }
    }

    private static func diagnosticText(dropped: Int, reason: String?) -> String {
        var text = "No frames received after \(Int(noFrameTimeout)) seconds. "
        if dropped > 0 {
            text += "The system dropped \(dropped) frame(s)"
            if let reason { text += " (\(reason))" }
            text += ". "
        }
        text += """
        The camera is connected, but iPadOS isn't delivering images. \
        The E02 always sends 240×320 JPEG frames whatever size it advertises; \
        on the Mac the system decoder rejects every one of them, and iPadOS seems to do the same. \
        Try “Test all formats”. If none works, the system camera route can't show this camera \
        (see ipad/README.md for the DriverKit route).
        """
        return text
    }

    // MARK: Format scan (repeats the Mac test: does any format deliver frames?)

    @MainActor
    func scanAllFormats(secondsPerFormat: Double = 3) async {
        guard let device = selectedDevice, !isScanningFormats else { return }
        isScanningFormats = true
        formatScanReport = nil
        var lines: [String] = []
        for (index, format) in device.formats.enumerated() {
            start(device: device, formatIndex: index)
            try? await Task.sleep(nanoseconds: UInt64(secondsPerFormat * 1_000_000_000))
            onTick()
            lines.append("\(Self.describe(format)): \(framesReceived) frames, \(framesDropped) dropped")
            if selectedDevice?.uniqueID != device.uniqueID { break }
        }
        let working = lines.filter { !$0.contains(": 0 frames") }
        formatScanReport = (working.isEmpty ? "No format delivered frames.\n\n" : "Formats with frames:\n" + working.joined(separator: "\n") + "\n\n")
            + "All formats:\n" + lines.joined(separator: "\n")
        isScanningFormats = false
    }

    static func describe(_ format: AVCaptureDevice.Format) -> String {
        let desc = format.formatDescription
        let dims = CMVideoFormatDescriptionGetDimensions(desc)
        let fourCC = CMFormatDescriptionGetMediaSubType(desc)
        let code = String(bytes: [24, 16, 8, 0].map { UInt8((fourCC >> $0) & 0xFF) }, encoding: .ascii) ?? "?"
        let maxFPS = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
        return "\(dims.width)×\(dims.height) \(code) \(Int(maxFPS.rounded())) fps"
    }

    // MARK: Rotation

    @MainActor
    func rotate() {
        guard !isRecording else { return }   // a video keeps one size
        quarterTurns = (quarterTurns + 1) % 4
    }

    static func rotate(_ image: CIImage, quarterTurns: Int) -> CIImage {
        let orientation: CGImagePropertyOrientation = [.up, .right, .down, .left][quarterTurns % 4]
        let r = image.oriented(orientation)
        return r.transformed(by: CGAffineTransform(translationX: -r.extent.minX, y: -r.extent.minY))
    }

    // MARK: Recording (MP4 → Photos)

    @MainActor
    func toggleRecording() {
        isRecording ? stopRecording() : startRecording()
    }

    @MainActor
    private func startRecording() {
        lock.lock()
        let last = latestImage
        lock.unlock()
        guard let last else { toast = "No image yet"; return }
        let size = CGSize(width: last.width, height: last.height)
        let ciContext = self.ciContext
        videoQueue.async { [weak self] in
            do {
                let r = try Recorder(size: size, ciContext: ciContext)
                self?.recorder = r
                DispatchQueue.main.async {
                    self?.isRecording = true
                    self?.recordingSeconds = 0
                    self?.recordingStart = Date()
                }
            } catch {
                DispatchQueue.main.async { self?.toast = "Can't record: \(error.localizedDescription)" }
            }
        }
    }

    @MainActor
    private func stopRecording() {
        isRecording = false
        recordingStart = nil
        videoQueue.async { [weak self] in
            guard let r = self?.recorder else { return }
            self?.recorder = nil
            r.finish { url, error in
                guard let url else {
                    DispatchQueue.main.async { self?.toast = "Recording failed: \(error?.localizedDescription ?? "no frames")" }
                    return
                }
                self?.saveVideo(url)
            }
        }
    }

    private func saveVideo(_ url: URL) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { self.toast = "No permission to add videos to Photos" }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = true
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: options)
            }) { ok, error in
                DispatchQueue.main.async {
                    self.toast = ok ? "Video saved to Photos" : "Couldn't save video: \(error?.localizedDescription ?? "unknown error")"
                }
            }
        }
    }

    // MARK: Snapshot

    @MainActor
    func snapshot() {
        lock.lock()
        let image = latestImage
        lock.unlock()
        guard let image else { toast = "No image yet"; return }
        guard let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.95) else {
            toast = "Couldn't convert the image"; return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { self.toast = "No permission to add photos" }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }) { ok, error in
                DispatchQueue.main.async {
                    self.toast = ok ? "Saved to Photos" : "Couldn't save: \(error?.localizedDescription ?? "unknown error")"
                }
            }
        }
    }

    // MARK: Session notifications

    @objc private func runtimeError(_ note: Notification) {
        let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
        DispatchQueue.main.async {
            self.sessionError = "Capture error: \(error?.localizedDescription ?? "unknown") (\(error?.code ?? 0))"
        }
    }

    @objc private func interrupted(_ note: Notification) {
        var reason = "Capture interrupted"
        if let raw = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int,
           let r = AVCaptureSession.InterruptionReason(rawValue: raw) {
            switch r {
            case .videoDeviceNotAvailableInBackground: reason += " (app in background)"
            case .videoDeviceInUseByAnotherClient: reason += " (camera used by another app)"
            case .videoDeviceNotAvailableWithMultipleForegroundApps: reason += " (Split View / Stage Manager)"
            default: reason += " (\(raw))"
            }
        }
        DispatchQueue.main.async { self.sessionError = reason }
    }
}

// MARK: - Frames

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let size = CGSize(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
        lock.lock()
        let fix = counterFixBlocks
        let turns = counterTurns
        lock.unlock()
        let ci = Self.rotate(blockFixer.image(from: pb, fixBlocks: fix), quarterTurns: turns)
        recorder?.append(ci, at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        let image = ciContext.createCGImage(ci, from: ci.extent)
        lock.lock()
        counterFrames += 1
        counterSize = size
        if let image { latestImage = image }
        lock.unlock()
        guard let image else { return }
        DispatchQueue.main.async { [weak self] in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self?.frameLayer?.contents = image
            CATransaction.commit()
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let reason = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil) as? String
        lock.lock()
        counterDropped += 1
        if let reason { counterDropReason = reason }
        lock.unlock()
    }
}
