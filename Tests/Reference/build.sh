#!/usr/bin/env bash
set -euo pipefail
archive=${1:?usage: build.sh ARCHIVE NEW_BUILD_DIRECTORY [configure options]}
destination=${2:?missing build directory}
shift 2
here=$(cd "$(dirname "$0")" && pwd)
printf '%s  %s\n' 65c1d2f78b9f2fb20082c38cbe47c951ad5839345876e46941612ee87f9a7ce1 "$archive" | shasum -a 256 -c -
mkdir "$destination"
tar -xzf "$archive" -C "$destination"
cd "$destination/opus-1.5.2"
export CC=clang
export CFLAGS='-O2 -ffp-contract=off -fno-vectorize -fno-slp-vectorize'
"$CC" --version
uname -m
./configure --disable-asm --disable-intrinsics --disable-rtcd --disable-shared "$@"
make -j6
make -j6 check SEED=42
"$CC" $CFLAGS -Iinclude "$here/corpus.c" .libs/libopus.a -lm -o ../corpus
cd ..
./corpus corpus.pcm corpus.bit
./corpus modes.pcm modes.bit --mode-bandwidths
cmp corpus.pcm modes.pcm
shasum -a 256 corpus.pcm corpus.bit modes.bit
