// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DecoMiniDriver",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "DecoMiniCore",
            targets: ["DecoMiniCore"]
        ),
        .executable(
            name: "DecoMiniDriver",
            targets: ["DecoMiniDriverApp"]
        ),
        .executable(
            name: "deco-probe",
            targets: ["DecoMiniProbe"]
        )
    ],
    targets: [
        .target(
            name: "DecoMiniCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "DecoMiniDriverApp",
            dependencies: ["DecoMiniCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "DecoMiniProbe",
            dependencies: ["DecoMiniCore"],
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        ),
        .testTarget(
            name: "DecoMiniCoreTests",
            dependencies: ["DecoMiniCore"]
        )
    ]
)
