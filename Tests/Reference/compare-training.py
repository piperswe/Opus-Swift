"""Compare the augmented feature and delayed PCM files from both dump_data tools."""
import argparse
import math
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("reference", type=Path)
parser.add_argument("swift", type=Path)
parser.add_argument("--complete", action="store_true", help="run every mode to normal exit at 5,000,000 frames")
parser.add_argument("--seed", type=int, default=42)
args = parser.parse_args()
frames = 5_000_000 if args.complete else 3072
environment = dict(os.environ, OPUS_TRAINING_SEED=str(args.seed))


def compare_files(expected, actual, fmt, count, tolerance, label):
    value = struct.Struct(fmt)
    with expected.open("rb") as a, actual.open("rb") as b:
        for start in range(0, count, 65536):
            size = min(count-start, 65536)*value.size
            one, two = a.read(size), b.read(size)
            if len(one) != size or len(two) != size:
                raise ValueError(f"{label}: short output at element {start}")
            if one == two:
                continue
            for index, (x, y) in enumerate(zip(value.iter_unpack(one), value.iter_unpack(two)), start):
                delta = abs(x[0]-y[0])
                if not math.isfinite(delta) or delta > tolerance:
                    raise ValueError(f"{label}: element {index}: {x[0]} vs {y[0]} (limit {tolerance})")
        if args.complete and (a.read(1) or b.read(1)):
            raise ValueError(f"{label}: unexpected trailing output")


with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    speech, noise = work / "speech.s16", work / "noise.s16"
    speech.write_bytes(b"".join(struct.pack("<h", (i%317-158)*65+(i%161-80)*32) for i in range(9600)))
    samples = b"".join(struct.pack("<h", ((i*1033)%3391-1695)) for i in range(65536))
    with noise.open("wb") as out:
        # The release reads another 2,822 frames after every noise seek.
        # A sparse file keeps those reads inside the input for seed 42 on both hosts.
        if args.complete:
            for block in range(512):
                out.seek(block*8*1024*1024)
                out.write(samples)
            out.truncate(4*1024**3)
        else:
            for _ in range(32):
                out.write(samples)

    for mode, columns, fmt, tolerance in [
        ("-train", 36, "<f", 5e-5), ("-btrain", 72, "<f", 5e-4), ("-ptrain", 312, "<b", 1)
    ]:
        files = []
        for name, program in [("C", args.reference), ("Swift", args.swift)]:
            features, pcm = work / f"{name}.features", work / f"{name}.pcm"
            argv = [noise, speech, features] if mode == "-ptrain" else [speech, features, pcm]
            sizes = [(features, frames*columns*struct.calcsize(fmt))]
            if mode != "-ptrain":
                sizes.append((pcm, frames*320))
            for path, _ in sizes:
                path.unlink(missing_ok=True)
            with subprocess.Popen([program, mode, *argv], env=environment) as proc:
                try:
                    if args.complete:
                        if proc.wait() != 0:
                            raise RuntimeError(f"{name} {mode} exited with {proc.returncode}")
                    else:
                        deadline = time.monotonic()+180
                        while any(not path.exists() or path.stat().st_size < size for path, size in sizes):
                            if proc.poll() is not None or time.monotonic() >= deadline:
                                raise RuntimeError(f"{name} {mode} failed to produce {frames} frames")
                            time.sleep(0.05)
                finally:
                    if proc.poll() is None:
                        proc.terminate()
            files.append([path for path, _ in sizes])
        compare_files(files[0][0], files[1][0], fmt, frames*columns, tolerance, mode+" features")
        if mode != "-ptrain":
            compare_files(files[0][1], files[1][1], "<h", frames*160, 0, mode+" PCM")
        print(f"{mode}: {frames} training frames matched (seed {args.seed})", flush=True)
