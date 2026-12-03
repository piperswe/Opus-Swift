#!/usr/bin/env bash
set -euo pipefail
ref=$(cd "${1:?usage: verify-custom.sh FEATURE_REFERENCE NATIVE_BIN}" && pwd)
native=$(cd "${2:?missing Native bin directory}" && pwd)
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
python3 "$root/Tests/Reference/check-exports.py" "$ref" "$native"
if ! grep -q '^#define FIXED_POINT 1' "$ref/config.h"; then
    "${CC:-clang}" -O2 -ffp-contract=off -I"$ref" -I"$ref/celt" -I"$ref/include" -I"$ref/dnn" -I"$ref/silk" "$root/Tests/Reference/fixed-transforms.c" "$ref/.libs/libopus.a" -lm -o "$tmp/transforms"
    for spec in 8000:80 44100:256 96000:960; do
        IFS=: read -r rate frame <<< "$spec"
        "$tmp/transforms" "$rate" "$frame" > "$tmp/hashes"
        cmp "$tmp/hashes" "$root/Tests/OpusTests/Fixtures/transforms-$rate-$frame.txt"
    done
fi
for version in original swift; do
    if [[ $version == original ]]; then link=("$ref/.libs/libopus.a" -lm)
    else link=("-L$native" -lOpusC "-Wl,-rpath,$native"); fi
    "${CC:-clang}" -O2 -DCUSTOM_MODES -I"$ref/include" "$root/Tests/Reference/custom-client.c" "${link[@]}" -o "$tmp/$version"
done
python3 "$root/Tests/Reference/compare-custom.py" "$tmp/original" "$tmp/swift"
if [[ $# -ge 3 ]]; then
    python3 "$root/Tests/Reference/check-custom-demo.py" "$ref/opus_custom_demo" "$3/opus_custom_demo"
fi
