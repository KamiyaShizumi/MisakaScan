// swift-tools-version: 5.9
import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let coreDir = packageDir.deletingLastPathComponent().appendingPathComponent("core")
let coreReleaseLib = coreDir.appendingPathComponent("target/release").path
let coreDebugLib = coreDir.appendingPathComponent("target/debug").path

let package = Package(
    name: "MisakaScanMac",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MisakaScanApp", targets: ["MisakaScanApp"]),
        .executable(name: "MisakaScanInstaller", targets: ["MisakaScanInstaller"]),
        .executable(name: "misaka-v550-probe", targets: ["MisakaV550Probe"]),
        .executable(name: "misaka-mac-selftest", targets: ["MisakaMacSelftest"]),
        .library(name: "MisakaScannerKit", targets: ["MisakaScannerKit"])
    ],
    targets: [
        .systemLibrary(
            name: "CMisakaScanCore",
            path: "Sources/CMisakaScanCore"
        ),
        .target(
            name: "CIOKitUSB",
            path: "Sources/CIOKitUSB",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit", .when(platforms: [.macOS])),
                .linkedFramework("CoreFoundation", .when(platforms: [.macOS]))
            ]
        ),
        .target(
            name: "MisakaScannerKit",
            dependencies: ["CMisakaScanCore", "CIOKitUSB"],
            path: "Sources/MisakaScannerKit",
            linkerSettings: [
                .unsafeFlags(["-L\(coreReleaseLib)", "-L\(coreDebugLib)"], .when(platforms: [.macOS])),
                .linkedLibrary("misaka_scan_core"),
                .linkedFramework("ImageCaptureCore", .when(platforms: [.macOS])),
                .linkedFramework("ImageIO", .when(platforms: [.macOS])),
                .linkedFramework("CoreGraphics", .when(platforms: [.macOS])),
                .linkedFramework("IOKit", .when(platforms: [.macOS])),
                .linkedFramework("AppKit", .when(platforms: [.macOS]))
            ]
        ),
        .executableTarget(
            name: "MisakaScanApp",
            dependencies: ["MisakaScannerKit"],
            path: "Sources/MisakaScanApp"
        ),
        .executableTarget(
            name: "MisakaScanInstaller",
            dependencies: ["MisakaScannerKit"],
            path: "Sources/MisakaScanInstaller"
        ),
        .executableTarget(
            name: "MisakaV550Probe",
            dependencies: ["MisakaScannerKit"],
            path: "Sources/MisakaV550Probe"
        ),
        .executableTarget(
            name: "MisakaMacSelftest",
            dependencies: ["MisakaScannerKit"],
            path: "Sources/MisakaMacSelftest"
        ),
        .testTarget(
            name: "MisakaScannerKitTests",
            dependencies: ["MisakaScannerKit"],
            path: "Tests/MisakaScannerKitTests"
        )
    ]
)
