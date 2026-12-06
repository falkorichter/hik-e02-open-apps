// Records the (fixed, rotated) frames to an H.264 MP4. Used on the video
// queue only. Frames are scaled 2× with nearest-neighbour sampling, like
// HIK-Android's recordings (480×640 for the upright camera image).
// SPDX-License-Identifier: Apache-2.0

import AVFoundation
import CoreImage

final class Recorder {
    let url: URL
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let ciContext: CIContext
    private let size: CGSize
    private var started = false
    private(set) var framesWritten = 0

    static let scale: CGFloat = 2

    /// `size` is the frame size before scaling.
    init(size: CGSize, ciContext: CIContext) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("HIK-iPad-\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: url)
        self.ciContext = ciContext
        let w = Int(size.width * Self.scale) & ~1, h = Int(size.height * Self.scale) & ~1   // H.264 wants even sizes
        self.size = CGSize(width: w, height: h)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 2_000_000],
        ])
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h,
        ])
        guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(input)
    }

    /// Appends one frame; frames of a different size (camera switched) are skipped.
    func append(_ image: CIImage, at time: CMTime) {
        if !started {
            guard writer.startWriting() else { return }
            writer.startSession(atSourceTime: time)
            started = true
        }
        guard input.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else { return }
        let scaled = image.samplingNearest()
            .transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
            .transformed(by: CGAffineTransform(scaleX: Self.scale, y: Self.scale))
        guard abs(scaled.extent.width - size.width) <= 1, abs(scaled.extent.height - size.height) <= 1 else { return }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
        guard let pb else { return }
        ciContext.render(scaled, to: pb)
        if adaptor.append(pb, withPresentationTime: time) { framesWritten += 1 }
    }

    func finish(_ done: @escaping @Sendable (URL?, Error?) -> Void) {
        guard started else { done(nil, nil); return }
        input.markAsFinished()
        let writer = self.writer, url = self.url
        writer.finishWriting {
            done(writer.status == .completed ? url : nil, writer.error)
        }
    }
}
