// HIK-iPad: live view of the HIKMICRO E02 thermal camera (UVC mode) on iPadOS 17+.
// SPDX-License-Identifier: Apache-2.0

import SwiftUI

@main
struct HIKiPadApp: App {
    @StateObject private var camera = CameraModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(camera)
                .preferredColorScheme(.dark)
        }
    }
}
