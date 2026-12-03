#!/usr/bin/env bash
# Inside the pinned x86-64 Swift container. The checkout can be mounted read-only.
set -euo pipefail
source_root=$(cd "$(dirname "$0")/../.." && pwd)
archive=${1:?usage: linux.sh OPUS_TARBALL VECTOR_DIRECTORY}
vectors=${2:?missing RFC 8251 vector directory}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Swift Foundation copies resource bundles during the build. Keep both ends
# of those copies on the Linux filesystem when the checkout is a Docker mount.
root="$work/package"
mkdir "$root"
tar -C "$source_root" --exclude=.build --exclude=.swiftpm -cf - Package.swift Sources Native Tests | tar -C "$root" -xf -
cd "$root"
swift --version
test "$(uname -m)" = x86_64
Tests/Reference/build.sh "$archive" "$work/ref" --disable-dependency-tracking
(cd "$work/ref" && sha256sum -c "$root/Tests/Reference/linux-x86_64.sha256")
OPUS_FULL_TESTS=1 swift test -c release --scratch-path "$work/core"
swift build --package-path Native -c release --scratch-path "$work/native"
core=$(swift build -c release --scratch-path "$work/core" --show-bin-path)
native=$(swift build --package-path Native -c release --scratch-path "$work/native" --show-bin-path)
ref="$work/ref/opus-1.5.2"
OPUS_FULL_TESTS=1 Tests/Reference/verify-packets.sh "$ref" "$core" "$native"
Tests/Reference/downstream.sh
python3 Tests/Reference/check-vectors.py "$core/opus_demo" "$ref/opus_compare" "$vectors"
"${CC:-clang}" -I"$ref/include" Tests/Reference/corpus.c -L"$native" -lOpusC -Wl,-rpath,"$native" -o "$work/swift-corpus"
"$work/swift-corpus" "$work/swift.pcm" "$work/swift.bit" --mode-bandwidths
cmp "$work/ref/corpus.pcm" "$work/swift.pcm"
parity=0
python3 Tests/Reference/encoder-parity.py "$ref/opus_demo" "$core/opus_demo" "$work/ref/corpus.pcm" --transitions "$work/ref/modes.bit" "$work/swift.bit" || parity=$?
Tests/Reference/build.sh "$archive" "$work/features" --disable-dependency-tracking --enable-dred --enable-deep-plc --enable-osce --enable-custom-modes
OPUS_FULL_TESTS=1 swift test -c release --traits DRED,OSCE,CustomModes,LossGen --scratch-path "$work/core"
swift build --package-path Native -c release --traits DRED,OSCE,CustomModes --scratch-path "$work/native"
OPUS_FULL_TESTS=1 Tests/Reference/verify-neural.sh "$work/features/opus-1.5.2" "$core" "$native"
Tests/Reference/verify-custom.sh "$work/features/opus-1.5.2" "$native" "$core"
Tests/Reference/build.sh "$archive" "$work/fixed" --enable-fixed-point --enable-custom-modes --disable-dependency-tracking
OPUS_FULL_TESTS=1 swift test -c release --traits FixedPoint,CustomModes --scratch-path "$work/swift-fixed"
fixedbin=$(swift build -c release --scratch-path "$work/swift-fixed" --show-bin-path)
swift build --package-path Native -c release --traits FixedPoint,CustomModes --scratch-path "$work/native-fixed"
fixednative=$(swift build --package-path Native -c release --scratch-path "$work/native-fixed" --show-bin-path)
Tests/Reference/verify-custom.sh "$work/fixed/opus-1.5.2" "$fixednative" "$fixedbin"
Tests/Reference/verify-fixed.sh "$work/fixed/opus-1.5.2" "$fixedbin" "$vectors" "$fixednative"
swift test -c release --traits FixedPoint,CustomModes,DRED,OSCE,LossGen --scratch-path "$work/swift-fixed"
swift build --package-path Native -c release --traits FixedPoint,CustomModes,DRED,OSCE --scratch-path "$work/native-fixed"
exit "$parity"
