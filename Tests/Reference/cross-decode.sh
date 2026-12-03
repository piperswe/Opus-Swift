#!/usr/bin/env bash
# Build the same mode-transition corpus through independent encoders. Both
# decoders check every stored range and opus_compare compares their stereo PCM.
set -euo pipefail
ref=${1:?missing built reference}
bin=${2:?missing Swift bin directory}
native=${3:?missing C compatibility library directory}
out=${4:?missing output directory}
cc=${CC:-clang}
"$cc" -O2 -I"$ref/include" Tests/Reference/corpus.c "$ref/.libs/libopus.a" -lm -o "$out/c-generator"
"$cc" -O2 -I"$ref/include" Tests/Reference/corpus.c -L"$native" -lOpusC -Wl,-rpath,"$native" -o "$out/swift-generator"
for encoder in c swift; do
    "$out/$encoder-generator" "$out/$encoder-input.pcm" "$out/$encoder-modes.bit" --mode-bandwidths
    "$ref/opus_demo" -d 48000 2 "$out/$encoder-modes.bit" "$out/c-decoder.pcm"
    "$bin/opus_demo" -d 48000 2 "$out/$encoder-modes.bit" "$out/swift-decoder.pcm"
    "$ref/opus_compare" -s "$out/c-decoder.pcm" "$out/swift-decoder.pcm"
done
cmp "$out/c-input.pcm" "$out/swift-input.pcm"
cmp "Tests/OpusTests/Fixtures/${5:-}forced-modes.bit" "$out/c-modes.bit"
