// swift-tools-version:5.9
import PackageDescription

// Swift port of hikstream. Uses Apple's IOUSBHost framework instead of libusb,
// so it has no third-party dependencies at all.
let package = Package(
    name: "hikstream",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "hikstream-swift", targets: ["hikstream"]),
    ],
    targets: [
        .executableTarget(
            name: "hikstream",
            path: "Sources/hikstream",
            linkerSettings: [.linkedFramework("IOUSBHost"), .linkedFramework("IOKit")]
        ),
    ]
)
