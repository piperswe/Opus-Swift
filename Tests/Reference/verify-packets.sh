#!/usr/bin/env bash
set -euo pipefail
ref=$(cd "${1:?usage: verify-packets.sh BUILT_UPSTREAM_DIRECTORY [SWIFT_BIN_DIR NATIVE_BIN_DIR]}" && pwd)
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
if [[ $# -eq 3 ]]; then
    swiftbin=$2
    native=$3
else
    swift build -c release
    swift build --package-path Native -c release
    swiftbin=$(swift build -c release --show-bin-path)
    native=$(swift build --package-path Native -c release --show-bin-path)
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
"${CC:-clang}" -ffp-contract=off -I"$ref/include" Tests/Reference/corpus.c "$ref/.libs/libopus.a" -lm -o "$tmp/corpus"
"${CC:-clang}" -O2 -DHAVE_CONFIG_H -I"$ref" -I"$ref/include" -I"$ref/silk" -I"$ref/celt" Tests/Reference/resampler.c "$ref/.libs/libopus.a" -lm -o "$tmp/resampler"
"${CC:-clang}" -O2 -DHAVE_CONFIG_H -I"$ref" -I"$ref/include" -I"$ref/celt" Tests/Reference/fixed-transforms.c "$ref/.libs/libopus.a" -lm -o "$tmp/transforms"
"${CC:-clang}" -O2 -ffp-contract=off -DHAVE_CONFIG_H -I"$ref" -I"$ref/src" -I"$ref/include" -I"$ref/celt" -I"$ref/silk" Tests/Reference/encoder-input-filter.c "$ref/.libs/libopus.a" -lm -o "$tmp/input-filter"
"$tmp/input-filter" > "$tmp/input-filter.txt"
cmp Tests/OpusTests/Fixtures/encoder-filter-float.txt "$tmp/input-filter.txt"
"$tmp/transforms" > "$tmp/transforms.txt"
cmp Tests/OpusTests/Fixtures/float-transforms.txt "$tmp/transforms.txt"
"${CC:-clang}" -O2 -DHAVE_CONFIG_H -I"$ref" -I"$ref/include" -I"$ref/celt" -I"$ref/silk" Tests/Reference/bandwidth-transition.c "$ref/.libs/libopus.a" -lm -o "$tmp/bandwidth-transition"
"$tmp/bandwidth-transition" > "$tmp/bandwidth-transition.txt"
cmp Tests/OpusTests/Fixtures/bandwidth-transition.txt "$tmp/bandwidth-transition.txt"
"$tmp/resampler" > "$tmp/resampler.txt"
cmp Tests/OpusTests/Fixtures/encoder-resampler.txt "$tmp/resampler.txt"
"${CC:-clang}" -O2 -DHAVE_CONFIG_H -I"$ref" -I"$ref/include" -I"$ref/silk" -I"$ref/celt" Tests/Reference/voice-activity.c "$ref/.libs/libopus.a" -lm -o "$tmp/voice-activity"
"$tmp/voice-activity" > "$tmp/voice-activity.txt"
cmp Tests/OpusTests/Fixtures/voice-activity.txt "$tmp/voice-activity.txt"
"${CC:-clang}" -O2 -DHAVE_CONFIG_H -I"$ref" -I"$ref/include" -I"$ref/silk" -I"$ref/celt" Tests/Reference/stereo-analysis.c "$ref/.libs/libopus.a" -lm -o "$tmp/stereo-analysis"
"$tmp/stereo-analysis" > "$tmp/stereo-analysis.txt"
cmp Tests/OpusTests/Fixtures/stereo-analysis.txt "$tmp/stereo-analysis.txt"
"${CC:-clang}" -O2 -ffp-contract=off -DHAVE_CONFIG_H -I"$ref" -I"$ref/src" -I"$ref/include" -I"$ref/celt" -I"$ref/silk" Tests/Reference/surround-analysis.c "$ref/.libs/libopus.a" -lm -o "$tmp/surround-analysis"
"$tmp/surround-analysis" > "$tmp/surround-analysis.txt"
cmp Tests/OpusTests/Fixtures/surround-analysis.txt "$tmp/surround-analysis.txt"
"${CC:-clang}" -O2 -I"$ref/include" Tests/Reference/surround-packets.c "$ref/.libs/libopus.a" -lm -o "$tmp/surround-packets"
"$tmp/surround-packets" > "$tmp/surround-packets.txt"
cmp Tests/OpusTests/Fixtures/surround-packets.txt "$tmp/surround-packets.txt"
"${CC:-clang}" -O2 -DHAVE_CONFIG_H -I"$ref" -I"$ref/include" -I"$ref/silk" -I"$ref/silk/float" -I"$ref/celt" Tests/Reference/lpc-analysis.c "$ref/.libs/libopus.a" -lm -o "$tmp/lpc-analysis"
"$tmp/lpc-analysis" > "$tmp/lpc-analysis.txt"
cmp Tests/OpusTests/Fixtures/lpc-analysis.txt "$tmp/lpc-analysis.txt"
"${CC:-clang}" -O2 -ffp-contract=off -DHAVE_CONFIG_H -I"$ref" -I"$ref/include" -I"$ref/silk" -I"$ref/silk/float" -I"$ref/celt" Tests/Reference/pitch-filter.c "$ref/.libs/libopus.a" -lm -o "$tmp/pitch-filter"
"${CC:-clang}" -O2 -ffp-contract=off -DHAVE_CONFIG_H -I"$ref" -I"$ref/include" -I"$ref/silk" -I"$ref/silk/float" -I"$ref/celt" Tests/Reference/pitch-search.c "$ref/.libs/libopus.a" -lm -o "$tmp/pitch-search"
"${CC:-clang}" -O2 -ffp-contract=off -DHAVE_CONFIG_H -I"$ref" -I"$ref/include" -I"$ref/silk" -I"$ref/silk/float" -I"$ref/celt" Tests/Reference/long-term-prediction.c "$ref/.libs/libopus.a" -lm -o "$tmp/long-term-prediction"
"$tmp/long-term-prediction" > "$tmp/long-term-prediction.txt"
cmp Tests/OpusTests/Fixtures/long-term-prediction.txt "$tmp/long-term-prediction.txt"
"$tmp/pitch-search" > "$tmp/pitch-search.txt"
cmp Tests/OpusTests/Fixtures/pitch-search.txt "$tmp/pitch-search.txt"
"$tmp/pitch-filter" > "$tmp/pitch-filter.txt"
cmp Tests/OpusTests/Fixtures/pitch-filter.txt "$tmp/pitch-filter.txt"
"${CC:-clang}" -O2 -I"$ref/include" Tests/Reference/speech-corpus.c "$ref/.libs/libopus.a" -lm -o "$tmp/unvoiced"
"${CC:-clang}" -O2 -ffp-contract=off -DHAVE_CONFIG_H -I"$ref" -I"$ref/src" -I"$ref/include" -I"$ref/silk" -I"$ref/celt" Tests/Reference/input-fade.c "$ref/.libs/libopus.a" -lm -o "$tmp/input-fade"
"$tmp/input-fade" > "$tmp/input-fade.txt"
cmp Tests/OpusTests/Fixtures/input-fade.txt "$tmp/input-fade.txt"
"$tmp/unvoiced" > "$tmp/unvoiced.bit"
cmp Tests/OpusTests/Fixtures/unvoiced.bit "$tmp/unvoiced.bit"
"$tmp/unvoiced" --periodic > "$tmp/voiced.bit"
cmp Tests/OpusTests/Fixtures/voiced.bit "$tmp/voiced.bit"
"$tmp/unvoiced" --fec > "$tmp/redundant-speech.bit"
cmp Tests/OpusTests/Fixtures/redundant-speech.bit "$tmp/redundant-speech.bit"
"${CC:-clang}" -O2 -I"$ref/include" Tests/Reference/speech-corpus.c -L"$native" -lOpusC -Wl,-rpath,"$native" -o "$tmp/swift-speech"
"$tmp/swift-speech" --fec > "$tmp/swift-redundant-speech.bit"
cmp "$tmp/redundant-speech.bit" "$tmp/swift-redundant-speech.bit"
"$tmp/unvoiced" --long-fec > "$tmp/long-speech.bit"
"$tmp/swift-speech" --long-fec > "$tmp/swift-long-speech.bit"
cmp Tests/OpusTests/Fixtures/long-speech.bit "$tmp/long-speech.bit"
cmp "$tmp/long-speech.bit" "$tmp/swift-long-speech.bit"
"${CC:-clang}" -O2 -ffp-contract=off -DHAVE_CONFIG_H -I"$ref" -I"$ref/include" -I"$ref/silk" -I"$ref/silk/float" -I"$ref/celt" Tests/Reference/voiced-quantizer.c "$ref/.libs/libopus.a" -lm -o "$tmp/voiced-quantizer"
"$tmp/voiced-quantizer" > "$tmp/voiced-quantizer.txt"
cmp Tests/OpusTests/Fixtures/voiced-quantizer.txt "$tmp/voiced-quantizer.txt"
"${CC:-clang}" -O2 -I"$ref/include" Tests/Reference/speech-delay.c "$ref/.libs/libopus.a" -lm -o "$tmp/speech-delay"
"$tmp/speech-delay" > "$tmp/speech-delay.txt"
cmp Tests/OpusTests/Fixtures/speech-delay.txt "$tmp/speech-delay.txt"
"${CC:-clang}" -O2 -I"$ref/include" Tests/Reference/encoder-modes.c "$ref/.libs/libopus.a" -lm -o "$tmp/encoder-modes"
"$tmp/encoder-modes" > "$tmp/encoder-modes.txt"
cmp Tests/OpusTests/Fixtures/encoder-modes.txt "$tmp/encoder-modes.txt"
"${CC:-clang}" -O2 -DHAVE_CONFIG_H -I"$ref" -I"$ref/src" -I"$ref/silk" -I"$ref/include" -I"$ref/celt" Tests/Reference/tonality.c "$ref/.libs/libopus.a" -lm -o "$tmp/tonality"
"$tmp/tonality" > "$tmp/tonality.txt"
"$tmp/tonality" --lookahead > "$tmp/tonality-lookahead.txt"
for name in tonality tonality-lookahead; do
python3 - "Tests/OpusTests/Fixtures/$name.txt" "$tmp/$name.txt" <<'PYTHON'
import math
import sys
from pathlib import Path
reference, actual = (Path(path).read_text().splitlines() for path in sys.argv[1:])
if len(reference) != len(actual):
    raise SystemExit("Tonality reference frame count differs")
for i, (left, right) in enumerate(zip(reference, actual)):
    a, b = left.split(), right.split()
    if len(a) != len(b) or any(not math.isclose(float(x), float(y), abs_tol=5e-5) for x, y in zip(a, b)):
        raise SystemExit(f"Tonality reference differs at row {i+1}: {left} / {right}")
PYTHON
done
"${CC:-clang}" -O2 -I"$ref/include" Tests/Reference/minimum-packets.c "$ref/.libs/libopus.a" -lm -o "$tmp/minimum-packets"
"$tmp/minimum-packets" > "$tmp/minimum-packets.txt"
cmp Tests/OpusTests/Fixtures/minimum-packets.txt "$tmp/minimum-packets.txt"
"$tmp/corpus" "$tmp/corpus.pcm" "$tmp/corpus.bit"
"$ref/opus_demo" -e restricted-lowdelay 48000 2 96000 -cbr "$tmp/corpus.pcm" "$tmp/lowdelay-cbr.bit"
cmp Tests/OpusTests/Fixtures/lowdelay-cbr.bit "$tmp/lowdelay-cbr.bit"
"$ref/opus_demo" -e audio 48000 2 32000 -cbr "$tmp/corpus.pcm" "$tmp/audio-cbr.bit"
cmp Tests/OpusTests/Fixtures/audio-cbr.bit "$tmp/audio-cbr.bit"
"$ref/opus_demo" -e voip 48000 2 20000 -cbr "$tmp/corpus.pcm" "$tmp/voip-cbr.bit"
cmp Tests/OpusTests/Fixtures/voip-cbr.bit "$tmp/voip-cbr.bit"
"${CC:-clang}" -ffp-contract=off -I"$ref/include" Tests/Reference/packet-client.c "$ref/.libs/libopus.a" -lm -o "$tmp/reference"
"${CC:-clang}" -ffp-contract=off -INative/Sources/OpusC/include Tests/Reference/packet-client.c -L"$native" -lOpusC -Wl,-rpath,"$native" -o "$tmp/port"
"$tmp/reference" < "$tmp/corpus.bit" > "$tmp/expected"
"$tmp/port" < "$tmp/corpus.bit" > "$tmp/actual"
cmp "$tmp/expected" "$tmp/actual"
"${CC:-clang}" -I"$ref/include" Tests/Reference/decoder-client.c "$ref/.libs/libopus.a" -lm -o "$tmp/reference-decoder"
"${CC:-clang}" -I"$ref/include" Tests/Reference/decoder-client.c -L"$native" -lOpusC -Wl,-rpath,"$native" -o "$tmp/swift-decoder"
"$tmp/reference-decoder" < "$tmp/corpus.bit" > "$tmp/expected-decoder"
"$tmp/swift-decoder" < "$tmp/corpus.bit" > "$tmp/actual-decoder"
diff -u "$tmp/expected-decoder" "$tmp/actual-decoder"
"${CC:-clang}" -I"$ref/include" Tests/Reference/recovery-client.c "$ref/.libs/libopus.a" -lm -o "$tmp/reference-recovery"
"${CC:-clang}" -I"$ref/include" Tests/Reference/recovery-client.c -L"$native" -lOpusC -Wl,-rpath,"$native" -o "$tmp/swift-recovery"
for fec in 0 1; do
    "$tmp/reference-recovery" 48000 2 "$fec" < "$tmp/corpus.bit" > "$tmp/reference.pcm"
    "$tmp/swift-recovery" 48000 2 "$fec" < "$tmp/corpus.bit" > "$tmp/swift.pcm"
    "$ref/opus_compare" -s "$tmp/reference.pcm" "$tmp/swift.pcm"
done
"${CC:-clang}" -O2 -I"$ref/include" Tests/Reference/dtx.c "$ref/.libs/libopus.a" -lm -o "$tmp/ref-dtx"
"${CC:-clang}" -O2 -I"$ref/include" Tests/Reference/dtx.c -L"$native" -lOpusC -Wl,-rpath,"$native" -o "$tmp/swift-dtx"
"$tmp/ref-dtx" > "$tmp/ref-dtx.bin"
"$tmp/swift-dtx" > "$tmp/swift-dtx.bin"
cmp Tests/OpusTests/Fixtures/dtx.bin "$tmp/ref-dtx.bin"
cmp "$tmp/ref-dtx.bin" "$tmp/swift-dtx.bin"
for client in encoder multistream surround; do
    "${CC:-clang}" -I"$ref/include" "Tests/Reference/$client-client.c" "$ref/.libs/libopus.a" -lm -o "$tmp/ref-$client"
    "${CC:-clang}" -I"$ref/include" "Tests/Reference/$client-client.c" -L"$native" -lOpusC -Wl,-rpath,"$native" -o "$tmp/swift-$client"
done
"$tmp/ref-surround" > "$tmp/ref-matrices"
"$tmp/swift-surround" > "$tmp/swift-matrices"
cmp "$tmp/ref-matrices" "$tmp/swift-matrices"
"$tmp/ref-multistream" < "$tmp/corpus.bit" > "$tmp/ref-ms"
"$tmp/swift-multistream" < "$tmp/corpus.bit" > "$tmp/swift-ms"
cmp "$tmp/ref-ms" "$tmp/swift-ms"
for impl in ref swift; do
    "$tmp/$impl-encoder" --speech < "$tmp/corpus.pcm" > "$tmp/$impl-speech-copy.bit"
    "$tmp/$impl-encoder" < "$tmp/corpus.pcm" > "$tmp/$impl.bit"
    "$ref/opus_demo" -d 48000 2 "$tmp/$impl.bit" "$tmp/reference.pcm"
    "$swiftbin/opus_demo" -d 48000 2 "$tmp/$impl.bit" "$tmp/swift.pcm"
    "$ref/opus_compare" -s "$tmp/reference.pcm" "$tmp/swift.pcm"
done
for setting in 'voip 20000' 'voip 32000' 'audio 96000'; do
    read -r application rate <<<"$setting"
    "$swiftbin/opus_demo" -e "$application" 48000 2 "$rate" -cbr "$tmp/corpus.pcm" "$tmp/speech.bit"
    "$ref/opus_demo" -d 48000 2 "$tmp/speech.bit" "$tmp/reference.pcm"
    "$swiftbin/opus_demo" -d 48000 2 "$tmp/speech.bit" "$tmp/swift.pcm"
    "$ref/opus_compare" -s "$tmp/reference.pcm" "$tmp/swift.pcm"
done
Tests/Reference/cross-decode.sh "$ref" "$swiftbin" "$native" "$tmp"
python3 Tests/Reference/encoder-parity.py "$ref/opus_demo" "$swiftbin/opus_demo" "$tmp/corpus.pcm" --transitions "$tmp/c-modes.bit" "$tmp/swift-modes.bit"
python3 Tests/Reference/check-demo-options.py "$ref/opus_demo" "$swiftbin/opus_demo"
python3 Tests/Reference/check-demo-streams.py "$ref/opus_demo" "$swiftbin/opus_demo" "$tmp/corpus.bit"
python3 Tests/Reference/compare-tools.py "$ref" "$swiftbin" "$tmp/corpus.bit"
if [[ ${OPUS_FULL_TESTS:-0} == 1 ]]; then
    "${CC:-clang}" -O2 -I"$ref/include" "$ref/tests/test_opus_decode.c" -L"$native" -lOpusC -Wl,-rpath,"$native" -lm -o "$tmp/upstream-decoder"
    "$tmp/upstream-decoder" 42
    "${CC:-clang}" -O2 -DHAVE_CONFIG_H -I"$ref" -I"$ref/include" -I"$ref/celt" "$ref/tests/test_opus_api.c" -L"$native" -lOpusC -Wl,-rpath,"$native" -lm -o "$tmp/upstream-api"
    "$tmp/upstream-api"
    "${CC:-clang}" -O2 -DHAVE_LRINTF -DHAVE_LRINT -DFLOATING_POINT -DVAR_ARRAYS -I"$ref/celt" -I"$ref/include" "$ref/tests/test_opus_projection.c" "$ref/src/mapping_matrix.c" -L"$native" -lOpusC -Wl,-rpath,"$native" -lm -o "$tmp/upstream-projection"
    "$tmp/upstream-projection"
    "${CC:-clang}" -O2 -DHAVE_CONFIG_H -I"$ref" -I"$ref/celt" -I"$ref/include" "$ref/tests/test_opus_encode.c" "$ref/tests/opus_encode_regressions.c" -L"$native" -lOpusC -Wl,-rpath,"$native" -lm -o "$tmp/upstream-encoder"
    "$tmp/upstream-encoder" 42
fi
