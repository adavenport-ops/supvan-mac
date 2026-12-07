// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SupvanMac",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SupvanCore", targets: ["SupvanCore"]),
        .library(name: "SupvanMac", targets: ["SupvanMac"]),
        .library(name: "SupvanLabels", targets: ["SupvanLabels"]),
        .executable(name: "e11print", targets: ["e11print"]),
        .executable(name: "SupvanPrintApp", targets: ["SupvanPrintApp"]),
        .executable(name: "supvan-mcp", targets: ["supvan-mcp"]),
        .library(name: "SupvanPreview", targets: ["SupvanPreview"]),
        .executable(name: "supvan-preview", targets: ["supvan-preview"]),
    ],
    targets: [
        // Pure Swift: protocol, LZMA, encoders, print flows. Builds and tests on Linux.
        .target(name: "SupvanCore"),
        // CoreBluetooth transport, PNG loading, frame log, settings. macOS only (guarded).
        .target(name: "SupvanMac", dependencies: ["SupvanCore", "SupvanLabels"]),
        .executableTarget(
            name: "e11print",
            dependencies: ["SupvanCore", "SupvanLabels", "SupvanMac"],
            linkerSettings: [
                // Embeds Info.plist (NSBluetoothAlwaysUsageDescription) so macOS lets the CLI use Bluetooth.
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                              "-Xlinker", "Resources/CLI-Info.plist"], .when(platforms: [.macOS])),
            ]
        ),
        .executableTarget(name: "SupvanPrintApp", dependencies: ["SupvanCore", "SupvanLabels", "SupvanMac", "SupvanPreview"]),
        // Templates, text, barcodes, CSV: everything above the encoder. Linux-testable.
        .target(name: "CBridgeHTTP", linkerSettings: [.linkedLibrary("curl")]),
        .target(name: "SupvanLabels", dependencies: ["SupvanCore", .target(name: "CBridgeHTTP", condition: .when(platforms: [.linux]))], resources: [.copy("Resources")]),
        // MCP protocol and printer tools, zero dependencies. Builds and tests on Linux (ADR 0002).
        .target(name: "SupvanMCP", dependencies: ["SupvanCore", "SupvanLabels"]),
        .executableTarget(
            name: "supvan-mcp",
            dependencies: ["SupvanCore", "SupvanLabels", "SupvanMCP", "SupvanMac"],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                              "-Xlinker", "Resources/MCP-Info.plist"], .when(platforms: [.macOS])),
            ]
        ),
        // Loopback-only, preview-only Streamable HTTP MCP service and bridge API. No Bluetooth, no filesystem input (ADR 0007).
        .target(name: "SupvanPreview", dependencies: ["SupvanCore", "SupvanLabels", "SupvanMCP"]),
        .executableTarget(name: "supvan-preview", dependencies: ["SupvanPreview"]),
        .testTarget(name: "SupvanCoreTests", dependencies: ["SupvanCore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "SupvanMacTests", dependencies: ["SupvanMac", "SupvanCore"]),
        .testTarget(name: "SupvanPrintAppTests", dependencies: [
            .target(name: "SupvanPreview", condition: .when(platforms: [.macOS])),
            .target(name: "SupvanPrintApp", condition: .when(platforms: [.macOS])),
            "SupvanCore", "SupvanLabels", "SupvanMac", "SupvanMCP",
        ]),
        .testTarget(name: "SupvanLabelsTests", dependencies: ["SupvanLabels", "SupvanCore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "SupvanMCPTests", dependencies: ["SupvanMCP", "SupvanCore", "SupvanLabels"]),
        .testTarget(name: "SupvanPreviewTests", dependencies: ["SupvanPreview", "SupvanMCP", "SupvanCore", "SupvanLabels"]),
    ]
)
