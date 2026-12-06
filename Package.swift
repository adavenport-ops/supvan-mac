// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SupvanMac",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SupvanCore", targets: ["SupvanCore"]),
        .library(name: "SupvanMac", targets: ["SupvanMac"]),
        .executable(name: "e11print", targets: ["e11print"]),
        .executable(name: "SupvanPrintApp", targets: ["SupvanPrintApp"]),
    ],
    targets: [
        // Pure Swift: protocol, LZMA, encoders, print flows. Builds and tests on Linux.
        .target(name: "SupvanCore"),
        // CoreBluetooth transport, PNG loading, frame log, settings. macOS only (guarded).
        .target(name: "SupvanMac", dependencies: ["SupvanCore"]),
        .executableTarget(
            name: "e11print",
            dependencies: ["SupvanCore", "SupvanMac"],
            linkerSettings: [
                // Embeds Info.plist (NSBluetoothAlwaysUsageDescription) so macOS lets the CLI use Bluetooth.
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                              "-Xlinker", "Resources/CLI-Info.plist"], .when(platforms: [.macOS])),
            ]
        ),
        .executableTarget(name: "SupvanPrintApp", dependencies: ["SupvanCore", "SupvanMac"]),
        .testTarget(name: "SupvanCoreTests", dependencies: ["SupvanCore"], resources: [.copy("Fixtures")]),
    ]
)
