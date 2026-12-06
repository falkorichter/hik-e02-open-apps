import ProjectDescription

// Signing team: export TUIST_DEVELOPMENT_TEAM=XXXXXXXXXX before `tuist generate`.
let team = Environment.developmentTeam.getString(default: "")

let baseSettings: SettingsDictionary = [
    "DEVELOPMENT_TEAM": .string(team),
    "CODE_SIGN_STYLE": "Automatic",
    "CODE_SIGN_IDENTITY": "Apple Development",
    "ENABLE_HARDENED_RUNTIME": "YES",
    "MACOSX_DEPLOYMENT_TARGET": "13.0",
    "SWIFT_VERSION": "5.0",
    "MARKETING_VERSION": "1.0",
    "CURRENT_PROJECT_VERSION": "1",
]

let project = Project(
    name: "HikCam",
    organizationName: "hikmikro",
    targets: [
        .target(
            name: "HikCam",
            destinations: .macOS,
            product: .app,
            bundleId: "org.hikmikro.HikCam",
            deploymentTargets: .macOS("13.0"),
            infoPlist: .extendingDefault(with: [
                "CFBundleDisplayName": "HikCam",
                "LSApplicationCategoryType": "public.app-category.utilities",
                "NSAppTransportSecurity": ["NSAllowsLocalNetworking": true],
            ]),
            sources: ["HikCam/**/*.swift"],
            entitlements: .file(path: "HikCam/HikCam.entitlements"),
            dependencies: [
                .target(name: "HikCamExtension"),
            ],
            settings: .settings(base: baseSettings)
        ),
        .target(
            name: "HikCamExtension",
            destinations: .macOS,
            product: .systemExtension,
            bundleId: "org.hikmikro.HikCam.Extension",
            deploymentTargets: .macOS("13.0"),
            infoPlist: .extendingDefault(with: [
                "CFBundleDisplayName": "HIKMICRO E02 Camera",
                "NSSystemExtensionUsageDescription": "Provides the HIKMICRO E02 thermal camera as a webcam.",
                "CMIOExtension": [
                    "CMIOExtensionMachServiceName": "$(TeamIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)",
                ],
            ]),
            sources: ["HikCamExtension/**/*.swift"],
            entitlements: .file(path: "HikCamExtension/HikCamExtension.entitlements"),
            dependencies: [
                .sdk(name: "CoreMediaIO", type: .framework),
            ],
            settings: .settings(base: baseSettings)
        ),
    ]
)
