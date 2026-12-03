// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "OpusNative",
    platforms: [.macOS(.v12), .iOS(.v15), .tvOS(.v15), .watchOS(.v8), .visionOS(.v1)],
    products: [.library(name: "OpusC", type: .dynamic, targets: ["OpusC", "CExports"])],
    traits: [
        "FixedPoint", "CustomModes", "DeepPLC", .trait(name: "DRED", enabledTraits: ["DeepPLC"]), .trait(name: "OSCE", enabledTraits: ["DeepPLC"]),
    ],
    dependencies: [.package(name: "Core", path: "..", traits: [
        .trait(name: "FixedPoint", condition: .when(traits: ["FixedPoint"])),
        .trait(name: "CustomModes", condition: .when(traits: ["CustomModes"])),
        .trait(name: "DeepPLC", condition: .when(traits: ["DeepPLC"])),
        .trait(name: "DRED", condition: .when(traits: ["DRED"])),
        .trait(name: "OSCE", condition: .when(traits: ["OSCE"])),
    ])],
    targets: [
        .target(name: "OpusC"),
        .target(name: "CExports", dependencies: [.product(name: "Opus", package: "Core")]),
    ]
)
