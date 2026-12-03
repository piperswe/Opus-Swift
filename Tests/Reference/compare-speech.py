"""Compare the speech demos and live C neural decoder state against scalar libopus."""
from pathlib import Path
import math
import struct
import subprocess
import sys

work, swift, fixtures = map(Path, sys.argv[1:])

def compare(label, expected, actual, fmt, tolerance):
    if len(expected) != len(actual) or not expected:
        raise ValueError(f"{label}: output sizes {len(expected)} and {len(actual)}")
    differences = (abs(a[0] - b[0]) for a, b in zip(struct.iter_unpack(fmt, expected),
                                                     struct.iter_unpack(fmt, actual)))
    worst = 0
    for index, difference in enumerate(differences):
        if not math.isfinite(difference) or difference > tolerance:
            raise ValueError(f"{label}: element {index} differs by {difference} (limit {tolerance})")
        worst = max(worst, difference)
    print(f"{label}: {len(expected)//struct.calcsize(fmt)} values, maximum difference {worst}")

pcm = work / "speech.pcm"
pcm.write_bytes(b"".join(struct.pack("<h", (i % 317 - 158) * 65 + (i % 161 - 80) * 32)
                         for i in range(9600)))
for program, mode, source, fmt, tolerance in [
    ("fargan_demo", "-features", pcm, "<f", 5e-5),
    ("fargan_demo", "-addlpc", work / "features", "<f", 5e-5),
    ("fargan_demo", "-fargan-synthesis", work / "features", "<h", 1),
    ("dump_data", "-test", pcm, "<f", 5e-5),
    ("dump_data", "-btest", pcm, "<f", 5e-4),
    ("dump_data", "-ptest", pcm, "<b", 1),
]:
    outputs = []
    for directory, name in [(work, "c"), (swift, "swift")]:
        target = work / (name + ".out")
        subprocess.run([directory / program, mode, source, target], check=True)
        outputs.append(target.read_bytes())
    compare(program + " " + mode, *outputs, fmt, tolerance)
    if mode == "-features":
        (work / "features").write_bytes(outputs[0])

for use_dred in [0, 1]:
    for complexity in [5, 6, 7]:
        args = [fixtures / "fec.bit", fixtures / "dred.packet", str(use_dred), str(complexity)]
        outputs = [subprocess.check_output([work / (name + "-deep"), *args]) for name in ["reference", "swift"]]
        compare(f"DRED={use_dred}, complexity={complexity}", *outputs, "<h", 1)
