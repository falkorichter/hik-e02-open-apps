import CoreMediaIO
import CoreText
import Foundation
import IOKit.audio
import os.log

private let log = Logger(subsystem: "org.hikmikro.HikCam", category: "extension")
private let kFrameRate: Int32 = 30
private let kWidth: Int32 = 1280
private let kHeight: Int32 = 720
/// Stable ID so apps remember the camera selection across restarts.
private let kDeviceID = UUID(uuidString: "6B1E6D2C-5C1F-4F0E-9E3A-2B6F0E1D7A01")!
private let kStreamID = UUID(uuidString: "6B1E6D2C-5C1F-4F0E-9E3A-2B6F0E1D7A02")!

// MARK: - Device

final class HikCamDeviceSource: NSObject, CMIOExtensionDeviceSource {
    private(set) var device: CMIOExtensionDevice!
    private var streamSource: HikCamStreamSource!

    private var streamingCounter = 0
    private var timer: DispatchSourceTimer?
    private let timerQueue = DispatchQueue(label: "hikcam.timer", qos: .userInteractive)

    private var videoDescription: CMFormatDescription!
    private var bufferPool: CVPixelBufferPool!
    private let bufferAuxAttributes: NSDictionary = [kCVPixelBufferPoolAllocationThresholdKey: 5]

    private let frameLock = NSLock()
    private var latestFrame: CGImage?
    private var latestFrameTime: CFAbsoluteTime = 0
    private var client: MJPEGClient!
    private var placeholder: CGImage?

    init(localizedName: String) {
        super.init()
        device = CMIOExtensionDevice(localizedName: localizedName, deviceID: kDeviceID, legacyDeviceID: nil, source: self)

        CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: kCVPixelFormatType_32BGRA,
                                       width: kWidth, height: kHeight, extensions: nil,
                                       formatDescriptionOut: &videoDescription)
        let attrs: NSDictionary = [
            kCVPixelBufferWidthKey: kWidth,
            kCVPixelBufferHeightKey: kHeight,
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as NSDictionary,
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs, &bufferPool)

        let duration = CMTime(value: 1, timescale: kFrameRate)
        let format = CMIOExtensionStreamFormat(formatDescription: videoDescription,
                                               maxFrameDuration: duration, minFrameDuration: duration,
                                               validFrameDurations: nil)
        streamSource = HikCamStreamSource(localizedName: "HIKMICRO E02 Video", streamID: kStreamID,
                                          streamFormat: format, device: device)
        do {
            try device.addStream(streamSource.stream)
        } catch {
            fatalError("Failed to add stream: \(error.localizedDescription)")
        }

        client = MJPEGClient { [weak self] image in
            guard let self else { return }
            self.frameLock.lock()
            self.latestFrame = image
            self.latestFrameTime = CFAbsoluteTimeGetCurrent()
            self.frameLock.unlock()
        }
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.deviceTransportType, .deviceModel] }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let props = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceTransportType) { props.transportType = kIOAudioDeviceTransportTypeVirtual }
        if properties.contains(.deviceModel) { props.model = "HIKMICRO E02 (via hikstream)" }
        return props
    }

    func setDeviceProperties(_ deviceProperties: CMIOExtensionDeviceProperties) throws {}

    func startStreaming() {
        timerQueue.async { [self] in
            streamingCounter += 1
            guard streamingCounter == 1 else { return }
            log.info("start streaming")
            client.start()
            let t = DispatchSource.makeTimerSource(flags: .strict, queue: timerQueue)
            t.schedule(deadline: .now(), repeating: 1.0 / Double(kFrameRate), leeway: .milliseconds(2))
            t.setEventHandler { [weak self] in self?.emitFrame() }
            t.resume()
            timer = t
        }
    }

    func stopStreaming() {
        timerQueue.async { [self] in
            guard streamingCounter > 0 else { return }
            streamingCounter -= 1
            guard streamingCounter == 0 else { return }
            log.info("stop streaming")
            timer?.cancel()
            timer = nil
            client.stop()
        }
    }

    private func emitFrame() {
        var pixelBuffer: CVPixelBuffer?
        let err = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, bufferPool,
                                                                      bufferAuxAttributes, &pixelBuffer)
        guard err == 0, let pb = pixelBuffer else { return }

        frameLock.lock()
        let fresh = CFAbsoluteTimeGetCurrent() - latestFrameTime < 2
        let image = fresh ? latestFrame : nil
        frameLock.unlock()

        render(image: image ?? placeholderImage(), into: pb)

        var timing = CMSampleTimingInfo()
        timing.presentationTimeStamp = CMClockGetTime(CMClockGetHostTimeClock())
        var sbuf: CMSampleBuffer?
        let st = CMSampleBufferCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, dataReady: true,
                                                    makeDataReadyCallback: nil, refcon: nil,
                                                    formatDescription: videoDescription, sampleTiming: &timing,
                                                    sampleBufferOut: &sbuf)
        guard st == 0, let sbuf else { return }
        streamSource.stream.send(sbuf, discontinuity: [],
                                 hostTimeInNanoseconds: UInt64(timing.presentationTimeStamp.seconds * Double(NSEC_PER_SEC)))
    }

    /// Aspect-fit the (portrait 240x320) camera image into the landscape frame.
    private func render(image: CGImage, into pb: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: Int(kWidth), height: Int(kHeight),
                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: Int(kWidth), height: Int(kHeight)))
        let scale = min(CGFloat(kWidth) / CGFloat(image.width), CGFloat(kHeight) / CGFloat(image.height))
        let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: (CGFloat(kWidth) - w) / 2, y: (CGFloat(kHeight) - h) / 2, width: w, height: h))
    }

    private func placeholderImage() -> CGImage {
        if let placeholder { return placeholder }
        let w = Int(kWidth), h = Int(kHeight)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        ctx.setFillColor(CGColor(red: 0.08, green: 0.08, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let lines = [("HIKMICRO E02", 56.0), ("Waiting for hikstream on localhost:8765", 30.0),
                     ("sudo hikstream   or   make install-daemon", 24.0)]
        var y = CGFloat(h) / 2 + 60
        for (text, size) in lines {
            let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
            let attr = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.85, alpha: 1),
            ])
            let line = CTLineCreateWithAttributedString(attr)
            let bounds = CTLineGetBoundsWithOptions(line, [])
            ctx.textPosition = CGPoint(x: (CGFloat(w) - bounds.width) / 2, y: y)
            CTLineDraw(line, ctx)
            y -= size * 2
        }
        placeholder = ctx.makeImage()!
        return placeholder!
    }
}

// MARK: - Stream

final class HikCamStreamSource: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    let device: CMIOExtensionDevice
    private let streamFormat: CMIOExtensionStreamFormat

    init(localizedName: String, streamID: UUID, streamFormat: CMIOExtensionStreamFormat, device: CMIOExtensionDevice) {
        self.device = device
        self.streamFormat = streamFormat
        super.init()
        stream = CMIOExtensionStream(localizedName: localizedName, streamID: streamID, direction: .source,
                                     clockType: .hostTime, source: self)
    }

    var formats: [CMIOExtensionStreamFormat] { [streamFormat] }

    var activeFormatIndex: Int = 0

    var availableProperties: Set<CMIOExtensionProperty> { [.streamActiveFormatIndex, .streamFrameDuration] }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let props = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { props.activeFormatIndex = 0 }
        if properties.contains(.streamFrameDuration) { props.frameDuration = CMTime(value: 1, timescale: kFrameRate) }
        return props
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {
        if let idx = streamProperties.activeFormatIndex { activeFormatIndex = idx }
    }

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool { true }

    func startStream() throws {
        (device.source as? HikCamDeviceSource)?.startStreaming()
    }

    func stopStream() throws {
        (device.source as? HikCamDeviceSource)?.stopStreaming()
    }
}

// MARK: - Provider

final class HikCamProviderSource: NSObject, CMIOExtensionProviderSource {
    private(set) var provider: CMIOExtensionProvider!
    private var deviceSource: HikCamDeviceSource!

    init(clientQueue: DispatchQueue?) {
        super.init()
        provider = CMIOExtensionProvider(source: self, clientQueue: clientQueue)
        deviceSource = HikCamDeviceSource(localizedName: "HIKMICRO E02")
        do {
            try provider.addDevice(deviceSource.device)
        } catch {
            fatalError("Failed to add device: \(error.localizedDescription)")
        }
    }

    func connect(to client: CMIOExtensionClient) throws {}
    func disconnect(from client: CMIOExtensionClient) {}

    var availableProperties: Set<CMIOExtensionProperty> { [.providerManufacturer] }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let props = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) { props.manufacturer = "hikmikro" }
        return props
    }

    func setProviderProperties(_ providerProperties: CMIOExtensionProviderProperties) throws {}
}
