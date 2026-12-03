#!/usr/bin/env bash
# The caller builds both Swift packages with --traits DRED,OSCE.
set -euo pipefail
ref=$(cd "${1:?usage: verify-neural.sh BUILT_FEATURE_REFERENCE SWIFT_BIN NATIVE_BIN}" && pwd)
bin=$(cd "${2:?missing Swift bin directory}" && pwd)
native=$(cd "${3:?missing Native bin directory}" && pwd)
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$root"
cc=${CC:-clang}
flags=(-O2 -ffp-contract=off -DDISABLE_NEON -U__SSE2__ -U__AVX__ -DHAVE_CONFIG_H "-I$ref" "-I$ref/include" "-I$ref/celt" "-I$ref/dnn")
# vec.h selects a SIMD path from compiler macros independently of configure.
"$cc" "${flags[@]}" -c "$ref/dnn/nnet_default.c" -o "$tmp/scalar.o"
"$cc" "${flags[@]}" Tests/Reference/dred-encoder-fixture.c "$tmp/scalar.o" "$ref/.libs/libopus.a" -lm -o "$tmp/extension-encoder"
"$tmp/extension-encoder" > "$tmp/redundancy.bit"
cmp Tests/OpusTests/Fixtures/redundancy.bit "$tmp/redundancy.bit"
"$tmp/extension-encoder" --long > "$tmp/redundancy-long.bit"
cmp Tests/OpusTests/Fixtures/redundancy-long.bit "$tmp/redundancy-long.bit"
"$cc" "${flags[@]}" Tests/Reference/dred-duration.c "$tmp/scalar.o" "$ref/.libs/libopus.a" -lm -o "$tmp/duration-ref"
"$cc" -I"$ref/include" Tests/Reference/dred-duration.c -L"$native" -lOpusC -Wl,-rpath,"$native" -o "$tmp/duration-swift"
"$tmp/duration-ref" > "$tmp/duration-ref.bit"
"$tmp/duration-swift" > "$tmp/duration-swift.bit"
cmp Tests/OpusTests/Fixtures/dred-duration.bit "$tmp/duration-ref.bit"
cmp "$tmp/duration-ref.bit" "$tmp/duration-swift.bit"
for demo in fargan_demo dump_data; do
    "$cc" "${flags[@]}" "$ref/dnn/$demo.c" "$tmp/scalar.o" "$ref/.libs/libopus.a" -lm -o "$tmp/$demo"
done
"$cc" "${flags[@]}" "$ref/dnn/lossgen_demo.c" "$ref/dnn/lossgen.c" "$ref/dnn/lossgen_data.c" -lm -o "$tmp/lossgen_demo"
"$tmp/lossgen_demo" 15 10000 > "$tmp/reference.loss"
"$bin/lossgen_demo" 15 10000 > "$tmp/swift.loss"
cmp "$tmp/reference.loss" "$tmp/swift.loss"
"$cc" "${flags[@]}" -DENABLE_LOSSGEN "-I$ref/src" "-I$ref/silk" "$ref/src/opus_demo.c" \
    "$ref/dnn/lossgen.c" "$ref/dnn/lossgen_data.c" "$ref/.libs/libopus.a" -lm -o "$tmp/loss-demo"
"$cc" -O2 -I"$ref/include" Tests/Reference/corpus.c "$ref/.libs/libopus.a" -lm -o "$tmp/corpus"
"$tmp/corpus" "$tmp/input.pcm" "$tmp/input.bit"
"$tmp/loss-demo" -e voip 48000 2 32000 -dred 20 -loss 20 "$tmp/input.pcm" "$tmp/voip-dred.bit"
cmp Tests/OpusTests/Fixtures/voip-dred.bit "$tmp/voip-dred.bit"
python3 Tests/Reference/encoder-parity.py "$tmp/loss-demo" "$bin/opus_demo" "$tmp/input.pcm" --dred
"$cc" -O2 -I"$ref/include" Tests/Reference/encoder-client.c "$tmp/scalar.o" "$ref/.libs/libopus.a" -lm -o "$tmp/reference-copy"
"$cc" -O2 -I"$ref/include" Tests/Reference/encoder-client.c -L"$native" -lOpusC -Wl,-rpath,"$native" -o "$tmp/swift-copy"
"$tmp/reference-copy" --dred < "$tmp/input.pcm" > "$tmp/reference-copy.bit"
"$tmp/swift-copy" --dred < "$tmp/input.pcm" > "$tmp/swift-copy.bit"
cmp "$tmp/reference-copy.bit" "$tmp/swift-copy.bit"
python3 Tests/Reference/check-demo-options.py "$tmp/loss-demo" "$bin/opus_demo"
for demo in "$tmp/loss-demo" "$bin/opus_demo"; do
    "$demo" -d 48000 2 -sim_loss 15 "$root/Tests/OpusTests/Fixtures/forced-modes.bit" "$tmp/simulated.pcm"
    "$demo" -d 48000 2 -lossfile "$tmp/reference.loss" "$root/Tests/OpusTests/Fixtures/forced-modes.bit" "$tmp/trace.pcm"
    cmp "$tmp/simulated.pcm" "$tmp/trace.pcm"
done
mkdir "$tmp/original" "$tmp/port"
(cd "$tmp/original" && "$ref/dump_weights_blob")
(cd "$tmp/port" && "$bin/dump_weights_blob")
cmp "$tmp/original/weights_blob.bin" "$tmp/port/weights_blob.bin"
"$cc" "${flags[@]}" Tests/Reference/deep-client.c "$tmp/scalar.o" "$ref/.libs/libopus.a" -lm -o "$tmp/reference-deep"
"$cc" -I"$ref/include" Tests/Reference/deep-client.c -L"$native" -lOpusC -Wl,-rpath,"$native" -o "$tmp/swift-deep"
python3 Tests/Reference/compare-speech.py "$tmp" "$bin" "$root/Tests/OpusTests/Fixtures"
python3 Tests/Reference/check-speech-files.py "$tmp" "$bin"
"$cc" "${flags[@]}" Tests/Reference/training-reference.c "$tmp/scalar.o" "$ref/.libs/libopus.a" -lm -o "$tmp/training"
if [[ ${OPUS_FULL_TESTS:-0} == 1 ]]; then
    python3 Tests/Reference/encoder-settings.py "$ref" > "$tmp/dred-encoder-settings.txt"
    cmp Tests/OpusTests/Fixtures/dred-encoder-settings.txt "$tmp/dred-encoder-settings.txt"
    python3 Tests/Reference/encoder-settings.py "$ref" --after-run-test1 > "$tmp/program-dred-encoder-settings.txt"
    cmp Tests/OpusTests/Fixtures/program-dred-encoder-settings.txt "$tmp/program-dred-encoder-settings.txt"
    python3 Tests/Reference/encoder-settings.py "$ref" --compare-library "$native"
    python3 Tests/Reference/compare-training.py "$tmp/training" "$bin/dump_data" --complete
    "$cc" -O2 -I"$ref/include" "$ref/tests/test_opus_dred.c" -L"$native" -lOpusC -Wl,-rpath,"$native" -lm -o "$tmp/test-dred"
    "$tmp/test-dred" 42
else
    python3 Tests/Reference/compare-training.py "$tmp/training" "$bin/dump_data"
    # The first gain change for this seed exercises the 0.01 double multiplier on both hosts.
    python3 Tests/Reference/compare-training.py "$tmp/training" "$bin/dump_data" --seed 16781
fi
