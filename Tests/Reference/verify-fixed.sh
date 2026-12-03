#!/usr/bin/env bash
set -euo pipefail
ref=$(cd "${1:?usage: verify-fixed.sh FIXED_REFERENCE SWIFT_BIN VECTORS}" && pwd)
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$root"
"${CC:-clang}" -O2 -I"$ref" -I"$ref/include" -I"$ref/celt" Tests/Reference/fixed-transforms.c "$ref/.libs/libopus.a" -lm -o "$tmp/transforms"
"${CC:-clang}" -O2 -ffp-contract=off -DHAVE_CONFIG_H -I"$ref" -I"$ref/src" -I"$ref/include" -I"$ref/celt" -I"$ref/silk" Tests/Reference/encoder-input-filter.c "$ref/.libs/libopus.a" -lm -o "$tmp/input-filter"
"$tmp/input-filter" > "$tmp/input-filter.txt"
cmp Tests/OpusTests/Fixtures/encoder-filter-fixed.txt "$tmp/input-filter.txt"
"${CC:-clang}" -O2 -DHAVE_CONFIG_H -I"$ref" -I"$ref/celt" -I"$ref/include" Tests/Reference/fixed-comb.c "$ref/.libs/libopus.a" -lm -o "$tmp/comb"
"${CC:-clang}" -O2 -DHAVE_CONFIG_H -I"$ref" -I"$ref/celt" -I"$ref/include" -I"$ref/silk" Tests/Reference/fixed-emphasis.c "$ref/.libs/libopus.a" -lm -o "$tmp/emphasis"
"${CC:-clang}" -O2 -DHAVE_CONFIG_H -I"$ref" -I"$ref/celt" -I"$ref/include" Tests/Reference/fixed-anti-collapse.c "$ref/.libs/libopus.a" -lm -o "$tmp/anti-collapse"
"$tmp/anti-collapse" > "$tmp/anti-collapse.txt"
cmp Tests/OpusTests/Fixtures/fixed-anti-collapse.txt "$tmp/anti-collapse.txt"
"${CC:-clang}" -O2 -DHAVE_CONFIG_H -I"$ref" -I"$ref/celt" -I"$ref/include" Tests/Reference/fixed-band-energy.c "$ref/.libs/libopus.a" -lm -o "$tmp/band-energy"
"$tmp/band-energy" > "$tmp/band-energy.txt"
cmp Tests/OpusTests/Fixtures/fixed-band-energy.txt "$tmp/band-energy.txt"
"${CC:-clang}" -O2 -DHAVE_CONFIG_H -I"$ref" -I"$ref/celt" -I"$ref/include" Tests/Reference/fixed-coarse-energy.c "$ref/.libs/libopus.a" -lm -o "$tmp/coarse-energy"
"$tmp/coarse-energy" > "$tmp/coarse-energy.txt"
cmp Tests/OpusTests/Fixtures/fixed-coarse-energy.txt "$tmp/coarse-energy.txt"
"$tmp/emphasis" > "$tmp/emphasis.txt"
cmp Tests/OpusTests/Fixtures/fixed-emphasis.txt "$tmp/emphasis.txt"
"$tmp/comb" > "$tmp/comb.txt"
cmp Tests/OpusTests/Fixtures/fixed-comb.txt "$tmp/comb.txt"
"${CC:-clang}" -O2 -DHAVE_CONFIG_H -I"$ref" -I"$ref/src" -I"$ref/include" -I"$ref/silk" -I"$ref/celt" Tests/Reference/input-fade.c "$ref/.libs/libopus.a" -lm -o "$tmp/fade"
"$tmp/fade" > "$tmp/fade.txt"
cmp Tests/OpusTests/Fixtures/fixed-input-fade.txt "$tmp/fade.txt"
for name in width transient resolution dynalloc vbr stereo-allocation pvq pitch silk-pitch silk-search silk-ltp silk-spectrum silk-shaping; do
    "${CC:-clang}" -O2 -DHAVE_CONFIG_H -I"$ref" -I"$ref/celt" -I"$ref/src" -I"$ref/include" -I"$ref/silk" "Tests/Reference/fixed-$name.c" "$ref/.libs/libopus.a" -lm -o "$tmp/$name"
    "$tmp/$name" > "$tmp/$name.txt"
    cmp "Tests/OpusTests/Fixtures/fixed-$name.txt" "$tmp/$name.txt"
done
"${CC:-clang}" -O2 -ffp-contract=off -DHAVE_CONFIG_H -I"$ref" -I"$ref/src" -I"$ref/include" -I"$ref/celt" -I"$ref/silk" Tests/Reference/tonality.c "$ref/.libs/libopus.a" -lm -o "$tmp/tonality"
"$tmp/tonality" > "$tmp/tonality.txt"
"$tmp/tonality" --lookahead > "$tmp/tonality-lookahead.txt"
for name in tonality tonality-lookahead; do
    python3 Tests/Reference/compare-analysis.py "Tests/OpusTests/Fixtures/fixed-$name.txt" "$tmp/$name.txt"
done
"$tmp/transforms" > "$tmp/hashes"
cmp Tests/OpusTests/Fixtures/fixed-transforms.txt "$tmp/hashes"
"${CC:-clang}" -O2 -DCUSTOM_MODES -I"$ref/include" Tests/Reference/custom-client.c "$ref/.libs/libopus.a" -lm -o "$tmp/custom"
"$tmp/custom" -d 44100 2 256 < Tests/OpusTests/Fixtures/custom.bit > "$tmp/fixed.pcm"
cmp Tests/OpusTests/Fixtures/custom-fixed.pcm "$tmp/fixed.pcm"
"${CC:-clang}" -O2 -I"$ref/include" Tests/Reference/speech-corpus.c "$ref/.libs/libopus.a" -lm -o "$tmp/reference-speech"
for fixture in unvoiced voiced redundant-speech long-speech reduced-dependency speech-bandwidth-switch speech-active-filter speech-fec-reset; do
    case "$fixture" in
        unvoiced) "$tmp/reference-speech" > "$tmp/speech.bit" ;;
        voiced) "$tmp/reference-speech" --periodic > "$tmp/speech.bit" ;;
        redundant-speech) "$tmp/reference-speech" --fec > "$tmp/speech.bit" ;;
        speech-fec-reset) "$tmp/reference-speech" --fec-reset > "$tmp/speech.bit" ;;
        speech-active-filter) "$tmp/reference-speech" --active-filter > "$tmp/speech.bit" ;;
        speech-bandwidth-switch) "$tmp/reference-speech" --bandwidth-switch > "$tmp/speech.bit" ;;
        reduced-dependency) "$tmp/reference-speech" --reduced-dependency > "$tmp/speech.bit" ;;
        long-speech) "$tmp/reference-speech" --long-fec > "$tmp/speech.bit" ;;
    esac
    cmp "$tmp/speech.bit" "Tests/OpusTests/Fixtures/fixed-$fixture.bit"
done
for spec in restricted-lowdelay:96000:lowdelay-cbr voip:20000:voip-cbr audio:32000:audio-cbr; do
    IFS=: read -r app rate fixture <<< "$spec"
    "$ref/opus_demo" -e "$app" 48000 2 "$rate" -cbr "$ref/../corpus.pcm" "$tmp/demo.bit"
    cmp "$tmp/demo.bit" "Tests/OpusTests/Fixtures/fixed-$fixture.bit"
done
cmp "$ref/../modes.bit" Tests/OpusTests/Fixtures/fixed-forced-modes.bit
Tests/Reference/verify-surround.sh "$ref" "$tmp" fixed- "${@:4}"
if [[ $# -ge 4 ]]; then
    Tests/Reference/cross-decode.sh "$ref" "$2" "$4" "$tmp" fixed-
    cmp "$tmp/c-modes.bit" "$tmp/swift-modes.bit"
fi
python3 Tests/Reference/encoder-parity.py "$ref/opus_demo" "$2/opus_demo" "$ref/../corpus.pcm" --fixed
python3 Tests/Reference/check-fixed-loss.py "$ref/opus_demo" "$2/opus_demo" "$ref/../corpus.pcm"
python3 Tests/Reference/check-vectors.py "$2/opus_demo" "$ref/opus_compare" "$3"
