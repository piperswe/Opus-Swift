#!/usr/bin/env bash
# Run on an Apple host with the simulator SDKs and Docker. Optional paths allow
# the two upstream inputs to be supplied from an existing download cache.
set -euo pipefail
if [[ ${1:-} != --snapshot ]]; then
    root=$(cd "$(dirname "$0")/../.." && pwd)
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    src=${1:-"$tmp/opus.tar.gz"}
    vectors=${2:-"$tmp/vectors.tar.gz"}
    if [[ $# -lt 1 ]]; then
        curl -fsSL https://github.com/xiph/opus/releases/download/v1.5.2/opus-1.5.2.tar.gz -o "$src"
    fi
    if [[ $# -lt 2 ]]; then
        curl -fsSL https://www.ietf.org/proceedings/98/slides/materials-98-codec-opus-newvectors-00.tar.gz -o "$vectors"
    fi
    src=$(cd "$(dirname "$src")" && pwd)/$(basename "$src")
    vectors=$(cd "$(dirname "$vectors")" && pwd)/$(basename "$vectors")
    printf '%s  %s\n' 6b26a22f9ba87b2b836906a9bb7afec5f8e54d49553b1200382520ee6fedfa55 "$vectors" | shasum -a 256 -c -
    tar -xzf "$vectors" -C "$tmp"
    # Both hosts build this copy, including any uncommitted codec edits at launch.
    mkdir "$tmp/package"
    rsync -a --exclude=.build --exclude=.swiftpm "$root/Package.swift" "$root/Sources" "$root/Native" "$root/Tests" "$tmp/package/"
    "$tmp/package/Tests/Reference/verify.sh" --snapshot "$tmp" "$src"
    exit
fi

# Run the driver from the same source snapshot used by both builds.
tmp=$2
src=$3
cd "$tmp/package"
Tests/Reference/build.sh "$src" "$tmp/default"
Tests/Reference/build.sh "$src" "$tmp/optional" --enable-dred --enable-deep-plc --enable-osce --enable-custom-modes
ref="$tmp/default/opus-1.5.2"
OPUS_FULL_TESTS=1 swift test -c release
swift build --package-path Native -c release
bin=$(swift build -c release --show-bin-path)
native=$(swift build --package-path Native -c release --show-bin-path)
OPUS_FULL_TESTS=1 Tests/Reference/verify-packets.sh "$ref" "$bin" "$native"
Tests/Reference/downstream.sh
Tests/Reference/apple-simulators.sh
Tests/Reference/apple-simulators.sh --traits DRED,OSCE,CustomModes
python3 Tests/Reference/check-vectors.py "$bin/opus_demo" "$ref/opus_compare" "$tmp/opus_newvectors"
OPUS_FULL_TESTS=1 swift test -c release --traits DRED,OSCE,CustomModes,LossGen
swift build -c release --package-path Native --traits DRED,OSCE,CustomModes
OPUS_FULL_TESTS=1 Tests/Reference/verify-neural.sh "$tmp/optional/opus-1.5.2" "$bin" "$native"
Tests/Reference/verify-custom.sh "$tmp/optional/opus-1.5.2" "$native" "$bin"
Tests/Reference/build.sh "$src" "$tmp/fixed" --enable-fixed-point --enable-custom-modes
OPUS_FULL_TESTS=1 swift test -c release --traits FixedPoint,CustomModes --scratch-path "$tmp/swift-fixed"
fixedbin=$(swift build -c release --scratch-path "$tmp/swift-fixed" --show-bin-path)
swift build --package-path Native -c release --traits FixedPoint,CustomModes --scratch-path "$tmp/native-fixed"
fixednative=$(swift build --package-path Native -c release --scratch-path "$tmp/native-fixed" --show-bin-path)
Tests/Reference/verify-custom.sh "$tmp/fixed/opus-1.5.2" "$fixednative" "$fixedbin"
Tests/Reference/verify-fixed.sh "$tmp/fixed/opus-1.5.2" "$fixedbin" "$tmp/opus_newvectors" "$fixednative"
swift test -c release --traits FixedPoint,CustomModes,DRED,OSCE,LossGen --scratch-path "$tmp/swift-fixed"
swift build --package-path Native -c release --traits FixedPoint,CustomModes,DRED,OSCE --scratch-path "$tmp/native-fixed"
failed=0
docker run --rm --platform linux/amd64 \
    --mount "type=bind,source=$tmp/package,target=/work,readonly" \
    --mount "type=bind,source=$src,target=/ref.tgz,readonly" \
    --mount "type=bind,source=$tmp/opus_newvectors,target=/vectors,readonly" \
    swift@sha256:e38e277944fab5b019177455679ffc4fdb2b19dd7eecf37698e5b6c5e58a1710 \
    bash -ec 'apt-get update -qq && apt-get install -y -qq make python3 && cd /work && Tests/Reference/linux.sh /ref.tgz /vectors' || failed=1
for trait in FixedPoint CustomModes DeepPLC DRED OSCE; do
    OPUS_FULL_TESTS=1 swift test -c release --traits "$trait" || failed=1
done
exit "$failed"
