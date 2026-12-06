// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SiliconPulse",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "CSMC",
            path: "Sources/CSMC",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(
            name: "SiliconPulse",
            dependencies: ["CSMC"],
            path: "Sources/SiliconPulse",
            linkerSettings: [.linkedFramework("IOKit"), .linkedLibrary("IOReport")]
        )
    ]
)
