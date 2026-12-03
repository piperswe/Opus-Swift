#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
mkdir -p Sources/Client
cat > Package.swift <<MANIFEST
// swift-tools-version: 6.1
import PackageDescription
let package = Package(name: "Consumer", platforms: [.macOS(.v12)],
    dependencies: [.package(name: "Codec", path: "$root")],
    targets: [.executableTarget(name: "Client", dependencies: [.product(name: "Opus", package: "Codec")])])
MANIFEST
cat > Sources/Client/main.swift <<'SWIFT'
import Opus
var decoder = try OpusDecoder(sampleRate: 48000, channels: 2)
let frame = try decoder.decodeInt16([0xfc, 0xff, 0xfe])
precondition(frame.count == 1920)
SWIFT
swift run -c release Client
