import ProjectDescription

// Signing team: export TUIST_DEVELOPMENT_TEAM=XXXXXXXXXX before `tuist generate`,
// or pick your (Personal) Team in Xcode under Signing & Capabilities.
let team = Environment.developmentTeam.getString(default: "")

let project = Project(
    name: "HIKiPad",
    organizationName: "falkorichter",
    targets: [
        .target(
            name: "HIKiPad",
            destinations: [.iPad],
            product: .app,
            bundleId: "falkorichter.opensource.ios.hike02",
            deploymentTargets: .iOS("17.0"),
            infoPlist: .extendingDefault(with: [
                "CFBundleDisplayName": "HIK-iPad",
                "CFBundleShortVersionString": "0.1.0",
                "CFBundleVersion": "1",
                "UILaunchScreen": [:],
                "UIRequiresFullScreen": false,
                "UISupportedInterfaceOrientations~ipad": [
                    "UIInterfaceOrientationPortrait",
                    "UIInterfaceOrientationPortraitUpsideDown",
                    "UIInterfaceOrientationLandscapeLeft",
                    "UIInterfaceOrientationLandscapeRight",
                ],
                "NSCameraUsageDescription": "HIK-iPad shows the live image of a HIKMICRO E02 thermal camera connected over USB-C.",
                "NSPhotoLibraryAddUsageDescription": "HIK-iPad saves snapshots of the thermal image to your photo library.",
            ]),
            sources: ["HIKiPad/Sources/**/*.swift"],
            resources: ["HIKiPad/Resources/**"],
            settings: .settings(base: [
                "DEVELOPMENT_TEAM": .string(team),
                "CODE_SIGN_STYLE": "Automatic",
                "SWIFT_VERSION": "5.0",
                "TARGETED_DEVICE_FAMILY": "2",
                "MARKETING_VERSION": "0.1.0",
                "CURRENT_PROJECT_VERSION": "1",
                "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "",
            ])
        ),
    ]
)
