// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SideStage",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "SideStage", targets: ["SideStage"])
    ],
    targets: [
        .executableTarget(
            name: "SideStage",
            path: "Sources/SideStage",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("VideoToolbox")
            ]
        ),
        .testTarget(
            name: "SideStageTests",
            dependencies: ["SideStage"],
            path: "Tests/SideStageTests"
        )
    ]
)
