#!/usr/bin/env bash
set -euo pipefail
ref=$(cd "${1:?usage: verify-custom.sh FEATURE_REFERENCE NATIVE_BIN}" && pwd)
native=$(cd "${2:?missing Native bin directory}" && pwd)
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
python3 "$root/Tests/Reference/check-exports.py" "$ref" "$native"
for version in original swift; do
    if [[ $version == original ]]; then link=("$ref/.libs/libopus.a" -lm)
    else link=("-L$native" -lOpusC "-Wl,-rpath,$native"); fi
    "${CC:-clang}" -O2 -DCUSTOM_MODES -I"$ref/include" "$root/Tests/Reference/custom-client.c" "${link[@]}" -o "$tmp/$version"
done
python3 "$root/Tests/Reference/compare-custom.py" "$tmp/original" "$tmp/swift"
if [[ $# -ge 3 ]]; then
    python3 "$root/Tests/Reference/check-custom-demo.py" "$ref/opus_custom_demo" "$3/opus_custom_demo"
fi
