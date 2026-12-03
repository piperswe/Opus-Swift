// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Opus",
    platforms: [.macOS(.v12), .iOS(.v15), .tvOS(.v15), .watchOS(.v8), .visionOS(.v1)],
    products: [
        .library(name: "Opus", targets: ["Opus"]),
        .executable(name: "fargan_demo", targets: ["fargan_demo"]),
        .executable(name: "lossgen_demo", targets: ["lossgen_demo"]),
        .executable(name: "dump_data", targets: ["dump_data"]),
        .executable(name: "dump_weights_blob", targets: ["dump_weights_blob"]),
        .executable(name: "opus_custom_demo", targets: ["opus_custom_demo"]),
        .executable(name: "opus_demo", targets: ["opus_demo"]),
        .executable(name: "opus_compare", targets: ["opus_compare"]),
        .executable(name: "repacketizer_demo", targets: ["repacketizer_demo"]),
    ],
    traits: [
        .trait(name: "LossGen", description: "Enable the neural packet loss simulator in opus_demo"),
        .trait(name: "FixedPoint", description: "Use fixed-point CELT and SILK arithmetic"),
        .trait(name: "CustomModes", description: "Support custom CELT sample rates and transform sizes"),
        .trait(name: "DeepPLC", description: "Enable neural packet-loss concealment"),
        .trait(name: "DRED", description: "Encode and decode deep redundancy", enabledTraits: ["DeepPLC"]),
        .trait(name: "OSCE", description: "Enable LACE and NoLACE speech enhancement", enabledTraits: ["DeepPLC"]),
    ],
    targets: [
        .target(name: "OpusNeural"),
        .target(name: "OpusLossGen", dependencies: ["OpusNeural"], resources: [.copy("lossgen.bin")]),
        .target(name: "OpusDeepPLCWeights", resources: [.copy("weights.bin")]),
        .target(name: "OpusDREDWeights", resources: [.copy("weights.bin")]),
        .target(name: "OpusOSCEWeights", resources: [.copy("weights.bin")]),
        .target(name: "Opus", dependencies: [
            .target(name: "OpusNeural", condition: .when(traits: ["DeepPLC"])),
            .target(name: "OpusDREDWeights", condition: .when(traits: ["DRED"])),
            .target(name: "OpusDeepPLCWeights", condition: .when(traits: ["DeepPLC"])),
            .target(name: "OpusOSCEWeights", condition: .when(traits: ["OSCE"])),
        ]),
        .executableTarget(name: "dump_data", dependencies: ["Opus","OpusNeural"]),
        .executableTarget(name: "fargan_demo", dependencies: ["Opus"]),
        .executableTarget(name: "lossgen_demo", dependencies: ["OpusNeural", "OpusLossGen"]),
        .executableTarget(name: "dump_weights_blob", dependencies: [
            "OpusDeepPLCWeights", "OpusDREDWeights",
            .target(name: "OpusOSCEWeights", condition: .when(traits: ["OSCE"])),
        ]),
        .executableTarget(name: "opus_custom_demo", dependencies: ["Opus","OpusNeural"]),
        .executableTarget(name: "opus_demo", dependencies: ["Opus", "OpusNeural",
            .target(name: "OpusLossGen", condition: .when(traits: ["LossGen"])),
        ]),
        .executableTarget(name: "opus_compare"),
        .executableTarget(name: "repacketizer_demo", dependencies: ["Opus"]),
        .testTarget(name: "OpusTests", dependencies: ["Opus", "OpusNeural"], resources: [.copy("Fixtures")]),
    ]
)
