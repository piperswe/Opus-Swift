#!/usr/bin/env bash
set -euo pipefail
ref=$(cd "${1:?usage: verify-fixed.sh FIXED_REFERENCE SWIFT_BIN VECTORS}" && pwd)
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$root"
"${CC:-clang}" -O2 -I"$ref" -I"$ref/include" -I"$ref/celt" Tests/Reference/fixed-transforms.c "$ref/.libs/libopus.a" -lm -o "$tmp/transforms"
"$tmp/transforms" > "$tmp/hashes"
cmp Tests/OpusTests/Fixtures/fixed-transforms.txt "$tmp/hashes"
"${CC:-clang}" -O2 -DCUSTOM_MODES -I"$ref/include" Tests/Reference/custom-client.c "$ref/.libs/libopus.a" -lm -o "$tmp/custom"
"$tmp/custom" -d 44100 2 256 < Tests/OpusTests/Fixtures/custom.bit > "$tmp/fixed.pcm"
cmp Tests/OpusTests/Fixtures/custom-fixed.pcm "$tmp/fixed.pcm"
python3 Tests/Reference/check-vectors.py "$2/opus_demo" "$ref/opus_compare" "$3"
