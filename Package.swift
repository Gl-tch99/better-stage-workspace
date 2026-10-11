// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BetterStage",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "BetterStage", targets: ["BetterStage"]),
    ],
    targets: [
        // Pure workspace model and command layer, independent of AppKit and system APIs.
        .target(name: "WorkspaceCore"),
        .executableTarget(
            name: "BetterStage",
            dependencies: ["WorkspaceCore"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(name: "WorkspaceCoreTests", dependencies: ["WorkspaceCore"]),
    ]
)
