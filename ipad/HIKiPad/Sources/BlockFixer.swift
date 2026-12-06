// Undoes iPadOS's block mix-up for the E02.
//
// The E02 always sends a 240×320 (portrait) JPEG, whatever format was
// negotiated. Asked for 320×240, iPadOS decodes it anyway, but lays the JPEG's
// 16×16 blocks (MCUs, 4:2:0 sampling) out 20 per row instead of 15. Both sizes
// hold 300 blocks, and the blocks themselves are intact, so moving block i from
// (i % 20, i / 20) back to (i % 15, i / 15) restores the camera's image exactly.
//
// This works on the decoder's own YUV 4:2:0 output, before any conversion to
// RGB: each MCU is 16×16 luma samples plus 8×8 CbCr pairs. Converting to RGB
// first (as an earlier version did) blends chroma across the wrongly placed
// neighbours and leaves a faint line every 16 rows.
// SPDX-License-Identifier: Apache-2.0

import CoreImage
import CoreVideo
import Foundation

final class BlockFixer {
    static let block = 16
    static let cameraWidth = 240, cameraHeight = 320          // what the E02 really sends
    static let scrambledWidth = 320, scrambledHeight = 240    // what iPadOS hands over

    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private var pool: CVPixelBufferPool?
    private var poolFormat: OSType = 0

    /// Makes an image from a bi-planar 4:2:0 pixel buffer (420f or 420v). With
    /// `fixBlocks`, a 320×240 buffer is turned back into the camera's upright
    /// 240×320 image; anything else is shown as it is.
    func image(from pb: CVPixelBuffer, fixBlocks: Bool) -> CGImage? {
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let format = CVPixelBufferGetPixelFormatType(pb)
        let biPlanar420 = format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        var source = pb
        if fixBlocks, biPlanar420, w == Self.scrambledWidth, h == Self.scrambledHeight,
           let fixed = unscramble(pb, format: format) {
            source = fixed
        }
        let ci = CIImage(cvPixelBuffer: source)
        return ciContext.createCGImage(ci, from: ci.extent)
    }

    private func unscramble(_ pb: CVPixelBuffer, format: OSType) -> CVPixelBuffer? {
        guard let out = makeBuffer(format: format) else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        CVPixelBufferLockBaseAddress(out, [])
        defer {
            CVPixelBufferUnlockBaseAddress(out, [])
            CVPixelBufferUnlockBaseAddress(pb, .readOnly)
        }
        let blocks = (Self.scrambledWidth / Self.block) * (Self.scrambledHeight / Self.block)
        // Plane 0: luma, 1 byte per pixel, 16×16 per block.
        // Plane 1: interleaved CbCr, 2 bytes per pair, 8×8 pairs per block.
        for (plane, size, bytesPerSample) in [(0, Self.block, 1), (1, Self.block / 2, 2)] {
            guard let s = CVPixelBufferGetBaseAddressOfPlane(pb, plane),
                  let d = CVPixelBufferGetBaseAddressOfPlane(out, plane) else { return nil }
            let src = s.assumingMemoryBound(to: UInt8.self), dst = d.assumingMemoryBound(to: UInt8.self)
            let srcStride = CVPixelBufferGetBytesPerRowOfPlane(pb, plane)
            let dstStride = CVPixelBufferGetBytesPerRowOfPlane(out, plane)
            let srcCols = Self.scrambledWidth / Self.block, dstCols = Self.cameraWidth / Self.block
            let rowBytes = size * bytesPerSample
            for i in 0..<blocks {
                let sx = (i % srcCols) * rowBytes, sy = (i / srcCols) * size
                let dx = (i % dstCols) * rowBytes, dy = (i / dstCols) * size
                for r in 0..<size {
                    memcpy(dst + (dy + r) * dstStride + dx, src + (sy + r) * srcStride + sx, rowBytes)
                }
            }
        }
        return out
    }

    private func makeBuffer(format: OSType) -> CVPixelBuffer? {
        if pool == nil || poolFormat != format {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: format,
                kCVPixelBufferWidthKey as String: Self.cameraWidth,
                kCVPixelBufferHeightKey as String: Self.cameraHeight,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            ]
            var p: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &p)
            pool = p; poolFormat = format
        }
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        return out
    }
}
