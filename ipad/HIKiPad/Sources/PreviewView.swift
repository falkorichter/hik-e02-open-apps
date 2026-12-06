// Shows the frames CameraModel hands over (already fixed and upright) in a
// CALayer, with an optional "pixelated" look (nearest-neighbour scaling shows
// the camera's 240×320 pixels as they are).
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import UIKit

struct PreviewView: UIViewRepresentable {
    let camera: CameraModel
    var pixelated: Bool

    func makeUIView(context: Context) -> FrameUIView {
        let view = FrameUIView()
        view.backgroundColor = .black
        view.frameLayer.contentsGravity = .resizeAspect
        camera.frameLayer = view.frameLayer
        return view
    }

    func updateUIView(_ view: FrameUIView, context: Context) {
        let filter: CALayerContentsFilter = pixelated ? .nearest : .linear
        view.frameLayer.magnificationFilter = filter
        view.frameLayer.minificationFilter = filter
        camera.frameLayer = view.frameLayer
    }

    final class FrameUIView: UIView {
        var frameLayer: CALayer { layer }
    }
}
