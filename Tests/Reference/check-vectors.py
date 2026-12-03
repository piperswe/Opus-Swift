"""Check the port against RFC 8251 with the independent C quality metric."""
import argparse
import concurrent.futures
import hashlib
import os
from pathlib import Path
import subprocess
import tempfile

parser = argparse.ArgumentParser()
parser.add_argument("decoder", type=Path)
parser.add_argument("compare", type=Path)
parser.add_argument("vectors", type=Path)
parser.add_argument("--celt-only", action="store_true", help="run vectors 01, 07 and 11")
args = parser.parse_args()
for line in Path(__file__).with_name("rfc8251.sha1").read_text().splitlines():
    checksum, name = line.split()
    if hashlib.sha1((args.vectors / name).read_bytes()).hexdigest() != checksum:
        raise SystemExit(f"Invalid RFC 8251 fixture: {name}")


def check(case):
    index, rate, channels = case
    prefix = args.vectors / f"testvector{index:02}"
    with tempfile.TemporaryDirectory() as tmp:
        pcm = Path(tmp) / "output.pcm"
        subprocess.run([args.decoder, "-d", str(rate), str(channels), prefix.with_suffix(".bit"), pcm],
                       env=dict(os.environ, OPUS_CHECK_FIRST_RANGE="1"), check=True)
        flags = (["-s"] if channels == 2 else []) + ["-r", str(rate)]
        for suffix in (".dec", "m.dec"):
            result = subprocess.run([args.compare, *flags, str(prefix) + suffix, pcm], capture_output=True, text=True)
            if result.returncode == 0:
                return f"{index:02} {rate} Hz {channels} ch {result.stderr.splitlines()[-1]}"
        raise RuntimeError(f"Vector {case} failed both reference PCM comparisons")


indices = (1, 7, 11) if args.celt_only else range(1, 13)
cases = [(i, r, c) for i in indices for r in (8000, 12000, 16000, 24000, 48000) for c in (1, 2)]
with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
    for message in pool.map(check, cases):
        print(message, flush=True)
