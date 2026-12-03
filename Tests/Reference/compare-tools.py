"""Compare both Swift tools against libopus 1.5.2 on deterministic PCM and packets."""
import pathlib
import struct
import subprocess
import sys
import tempfile

reference, swift, corpus = map(pathlib.Path, sys.argv[1:])


def run(tool, *args):
    result = subprocess.run([tool, *args], capture_output=True)
    return result.returncode, result.stderr


with tempfile.TemporaryDirectory() as directory:
    work = pathlib.Path(directory)
    pcm = work / "stereo.pcm"
    samples = [((i * 971) % 65536) - 32768 for i in range(2 * 960)]
    pcm.write_bytes(struct.pack("<1920h", *samples))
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
    for options in ([], ["-split"], ["-merge", "2"], ["-merge", "3", "-split"]):
        expected, actual = work / "expected.bit", work / "actual.bit"
        a = run(reference / "repacketizer_demo", *options, corpus, expected)
        b = run(swift / "repacketizer_demo", *options, corpus, actual)
        if a != b or expected.read_bytes() != actual.read_bytes():
            raise SystemExit(f"repacketizer mismatch for {options}: {a} vs {b}")
print("30 PCM comparisons and four repacketizer transcripts match")

# Feed the Swift CELT encoder's bitstream (including per-record entropy ranges)
# directly to the independent reference decoder, then compare the two PCM outputs.
with tempfile.TemporaryDirectory() as directory:
    work = pathlib.Path(directory)
    pcm, bit = work / "in.pcm", work / "encoded.bit"
    for channels in (1, 2):
        samples = [((i * 83 + i // 19 * 277) % 29000) - 14500 for i in range(960 * 12 * channels)]
        pcm.write_bytes(struct.pack(f"<{len(samples)}h", *samples))
        for duration in ("2.5", "5", "10", "20"):
            subprocess.run([swift / "opus_demo", "-e", "restricted-lowdelay", "48000", str(channels),
                            "96000", "-cbr", "-framesize", duration, pcm, bit], check=True)
            a, b = work / "reference.pcm", work / "swift.pcm"
            for impl, path in [(reference, a), (swift, b)]:
                result = subprocess.run([impl / "opus_demo", "-d", "48000", str(channels), bit, path], capture_output=True)
                if result.returncode or b"mismatch" in result.stderr.lower():
                    raise SystemExit(result.stderr.decode())
            # opus_compare always reads stereo reference PCM.
            if channels == 1:
                raw = a.read_bytes()
                a.write_bytes(b"".join(raw[i:i+2]*2 for i in range(0,len(raw),2)))
            result = run(reference / "opus_compare", *(["-s"] if channels == 2 else []), a, b)
            if result[0]:
                raise SystemExit(result[1].decode())
print("Both decoders accept the Swift encoder's mono and stereo packets at all four CELT frame sizes")

with tempfile.TemporaryDirectory() as directory:
    work = pathlib.Path(directory)
    trace = work / "loss.txt"
    trace.write_text("\n".join(str(int(i % 11 in (3, 4, 8))) for i in range(48)))
    for extra in (["-lossfile", trace, "-inbandfec"], ["-loss", "13"]):
        actual, expected = work / "swift.pcm", work / "original.pcm"
        for impl, path in [(reference, expected), (swift, actual)]:
            result = run(impl / "opus_demo", "-d", "48000", "2", "-dec_complexity", "0", *extra, corpus, path)
            if result[0]: raise SystemExit(result[1].decode())
        result = run(reference / "opus_compare", "-s", expected, actual)
        if result[0]: raise SystemExit(result[1].decode())
        a = run(reference / "opus_demo", "-d", "48000", "2", *extra, corpus, expected)
        b = run(swift / "opus_demo", "-d", "48000", "2", *extra, corpus, actual)
        if a != b:
            raise SystemExit(f"Loss statistics differ for {extra}: {a} vs {b}")
print("Reference and Swift demo loss simulation passed the PCM and transcript comparisons")

with tempfile.TemporaryDirectory() as directory:
    work = pathlib.Path(directory)
    pcm = work / "in.pcm"
    samples = [((i*117 + i//2*17) % 32000)-16000 for i in range(25*960*2)]
    pcm.write_bytes(struct.pack(f"<{len(samples)}h", *samples))
    for app, options in [
        ("audio", []), ("voip", ["-framesize", "60", "-inbandfec", "-loss", "15"]),
        ("restricted-lowdelay", ["-cbr", "-bandwidth", "FB"]),
        ("audio", ["-delayed-decision"]), ("voip", ["-random_framesize"]),
    ]:
        for mode in [[], ["-e"]]:
            flags = [*mode, app, "48000", "2", "32000", *options, pcm]
            a = run(reference / "opus_demo", *flags, work / "reference.out")
            b = run(swift / "opus_demo", *flags, work / "swift.out")
            if a != b or a[0]:
                raise SystemExit(f"Demo transcript differs for {flags}: {a} vs {b}")
            if mode and "-random_framesize" in options and (work/"reference.out").read_bytes() != (work/"swift.out").read_bytes():
                raise SystemExit("Variable-duration packet bytes or final ranges differ")
print("Ten encoder and loopback bitrate transcripts match")

# The demo skips its range comparison after loss and on the first record.
# The conformance job also checks the first record against its supplied range.
with tempfile.TemporaryDirectory() as directory:
    import os

    work = pathlib.Path(directory)
    source = corpus.read_bytes()
    first, expected = struct.unpack_from(">II", source)
    second, next_range = struct.unpack_from(">II", source, 8+first)
    one = source[:8+first]
    two = source[8+first:16+first+second]
    def change_range(record, expected_range):
        return record[:4]+struct.pack(">I", expected_range ^ 1)+record[8:]
    cases = [change_range(one, expected), one+change_range(two, next_range),
             one+bytes(8)+change_range(two, next_range), one+bytes(3),
             one+struct.pack(">I", 1501), one+struct.pack(">I", 0xffffffff),
             one+struct.pack(">II", 3, 0)+bytes(2),
             struct.pack(">II", 1, 0)+bytes([3])+one]
    for index, data in enumerate(cases):
        stream = work / "input.bit"
        stream.write_bytes(data)
        results = []
        for impl, name in [(reference, "C"), (swift, "Swift")]:
            pcm = work / f"{name}.pcm"
            result = run(impl / "opus_demo", "-d", "48000", "2", stream, pcm)
            results.append((*result, pcm.stat().st_size))
        if results[0] != results[1]:
            raise SystemExit(f"Decoder record case {index}: C {results[0]}, Swift {results[1]}")
    stream.write_bytes(change_range(one, expected))
    result = subprocess.run([swift / "opus_demo", "-d", "48000", "2", stream, work / "strict.pcm"],
                            capture_output=True, env=dict(os.environ, OPUS_CHECK_FIRST_RANGE="1"))
    if result.returncode == 0 or b"mismatch between encoder and decoder in frame 0" not in result.stderr:
        raise SystemExit("Vector verification did not reject the first packet's incorrect final range")
print("Eight decoder record, range and exit comparisons passed")
