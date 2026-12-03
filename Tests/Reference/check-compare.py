"""Compare the opus_compare CLI with the pinned C release."""
import pathlib
import struct
import subprocess
import sys
import tempfile

reference, swift = map(pathlib.Path, sys.argv[1:])


def run(tool, *args):
    result = subprocess.run([tool, *args], capture_output=True)
    return result.returncode, result.stderr


with tempfile.TemporaryDirectory() as directory:
    work = pathlib.Path(directory)
    pcm = work / "stereo.pcm"
    samples = [((i * 971) % 65536) - 32768 for i in range(2 * 960)]
    pcm.write_bytes(struct.pack("<1920h", *samples))

    empty, short, missing = (work / name for name in ("empty", "short", "missing"))
    empty.touch()
    short.write_bytes(bytes(4 * 37 + 3))
    compare_cases = [
        ([], b""), (["-r"], b""), (["-s", "-r", "8000", pcm, pcm, pcm], b""),
        (["-r", "44100", pcm, pcm], b""), (["-r", "Hz", pcm, pcm], b""),
        ([missing, pcm], b""), ([pcm, missing], b""), ([missing, empty], b""),
        ([empty, empty], b""), (["-s", short, short], b""), ([short, empty], b""),
        (["-r", "8000", short, short], b""), (["-s", pcm, pcm, "ignored"], b""),
        (["-s", "-r", "  +48000Hz", pcm, pcm], b""),
        (["-s", "/dev/stdin", pcm], pcm.read_bytes() + b"\xff"),
        (["-s", pcm, "/dev/stdin"], pcm.read_bytes() + b"\x01\x02\x03"),
    ]
    for args, stdin in compare_cases:
        # Give the two processes the same argv[0] for the usage diagnostic.
        results = [
            subprocess.run(["opus_compare", *args], executable=tool_directory / "opus_compare",
                           input=stdin, capture_output=True)
            for tool_directory in (reference, swift)
        ]
        expected, actual = [(r.returncode, r.stdout, r.stderr) for r in results]
        if actual != expected:
            raise SystemExit(f"opus_compare {args}: {actual} vs {expected}")
    print(f"{len(compare_cases)} opus_compare argument, file and stream cases match")

    for rate in (8000, 12000, 16000, 24000, 48000):
        step = 48000 // rate
        for channels in (1, 2):
            for attenuation in (1, 2, 100):
                candidate = []
                for i in range(0, len(samples), 2 * step):
                    pair = samples[i : i + 2]
                    if channels == 1:
                        pair = [int(sum(pair) / 2)]
                    candidate.extend(int(x / attenuation) for x in pair)
                decoded = work / "decoded.pcm"
                decoded.write_bytes(struct.pack(f"<{len(candidate)}h", *candidate))
                args = (["-s"] if channels == 2 else []) + ["-r", str(rate), pcm, decoded]
                expected = run(reference / "opus_compare", *args)
                actual = run(swift / "opus_compare", *args)
                if actual != expected:
                    raise SystemExit(f"comparison mismatch at {rate} Hz, {channels} ch: {actual} vs {expected}")
print("30 mono and stereo quality scores and exit codes match")
