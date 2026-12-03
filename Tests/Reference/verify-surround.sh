#!/usr/bin/env bash
set -euo pipefail
ref=${1:?missing reference directory}
tmp=${2:?missing output directory}
prefix=${3:-}
"${CC:-clang}" -O2 -I"$ref/include" Tests/Reference/channel-transition.c "$ref/.libs/libopus.a" -lm -o "$tmp/channel-transition"
"$tmp/channel-transition" > "$tmp/channel-transition.bit"
cmp "Tests/OpusTests/Fixtures/${prefix}channel-transition.bit" "$tmp/channel-transition.bit"
"$tmp/channel-transition" --bandwidth > "$tmp/bandwidth-transition.bit"
cmp "Tests/OpusTests/Fixtures/${prefix}bandwidth-transition.bit" "$tmp/bandwidth-transition.bit"
"$tmp/channel-transition" --intensity > "$tmp/intensity-transition.bit"
cmp "Tests/OpusTests/Fixtures/${prefix}intensity-transition.bit" "$tmp/intensity-transition.bit"
"${CC:-clang}" -O2 -I"$ref/include" Tests/Reference/silence-transition.c "$ref/.libs/libopus.a" -lm -o "$tmp/silence-transition"
"$tmp/silence-transition" > "$tmp/silence-transition.bit"
cmp "Tests/OpusTests/Fixtures/${prefix}silence-transition.bit" "$tmp/silence-transition.bit"
"$tmp/silence-transition" --rate-switch > "$tmp/rate-switch.bit"
cmp "Tests/OpusTests/Fixtures/${prefix}rate-switch.bit" "$tmp/rate-switch.bit"
"${CC:-clang}" -O2 -ffp-contract=off -DHAVE_CONFIG_H -I"$ref" -I"$ref/src" -I"$ref/include" -I"$ref/celt" -I"$ref/silk" Tests/Reference/surround-analysis.c "$ref/.libs/libopus.a" -lm -o "$tmp/surround-analysis"
"$tmp/surround-analysis" > "$tmp/surround-analysis.txt"
cmp "Tests/OpusTests/Fixtures/${prefix}surround-analysis.txt" "$tmp/surround-analysis.txt"
"${CC:-clang}" -O2 -I"$ref/include" Tests/Reference/surround-packets.c "$ref/.libs/libopus.a" -lm -o "$tmp/surround-packets"
"$tmp/surround-packets" > "$tmp/surround-packets.txt"
cmp "Tests/OpusTests/Fixtures/${prefix}surround-packets.txt" "$tmp/surround-packets.txt"
"${CC:-clang}" -O2 -I"$ref/include" Tests/Reference/projection-packets.c "$ref/.libs/libopus.a" -lm -o "$tmp/projection"
"$tmp/projection" > "$tmp/reference-projection.bit"
cmp "Tests/OpusTests/Fixtures/${prefix}projection.bit" "$tmp/reference-projection.bit"
if [[ $# -ge 4 ]]; then
    native=$4
    "${CC:-clang}" -O2 -I"$ref/include" Tests/Reference/multistream-client.c "$ref/.libs/libopus.a" -lm -o "$tmp/ref-multistream"
    "${CC:-clang}" -O2 -I"$ref/include" Tests/Reference/multistream-client.c -L"$native" -lOpusC -Wl,-rpath,"$native" -o "$tmp/swift-multistream"
    "$tmp/ref-multistream" < "$ref/../corpus.bit" > "$tmp/ref-ms"
    "$tmp/swift-multistream" < "$ref/../corpus.bit" > "$tmp/swift-ms"
    cmp "$tmp/ref-ms" "$tmp/swift-ms"
    "${CC:-clang}" -O2 -I"$ref/include" Tests/Reference/surround-packets.c -L"$native" -lOpusC -Wl,-rpath,"$native" -o "$tmp/swift-surround"
    "$tmp/surround-packets" --packets > "$tmp/reference-surround.bit"
    "$tmp/swift-surround" --packets > "$tmp/swift-surround.bit"
    cmp "$tmp/reference-surround.bit" "$tmp/swift-surround.bit"
    "${CC:-clang}" -O2 -I"$ref/include" Tests/Reference/projection-packets.c -L"$native" -lOpusC -Wl,-rpath,"$native" -o "$tmp/swift-projection"
    "$tmp/swift-projection" > "$tmp/swift-projection.bit"
    cmp "$tmp/reference-projection.bit" "$tmp/swift-projection.bit"
fi
