"""Compare libopus and Swift demo records, reporting the first divergent frame."""
import argparse
import struct
import subprocess
import tempfile
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("reference", type=Path)
parser.add_argument("swift", type=Path)
parser.add_argument("pcm", type=Path)
parser.add_argument("--fixed", action="store_true", help="Compare fixed-point CELT and SILK packets")
parser.add_argument("--dred", action="store_true", help="Compare packets with deep redundancy enabled")
parser.add_argument("--transitions", type=Path, nargs=2, metavar=("REFERENCE", "SWIFT"))
args = parser.parse_args()


def records(path):
    data = path.read_bytes()
    pos = 0
    while pos < len(data):
        length, final = struct.unpack_from(">II", data, pos)
        pos += 8
        if not 0 < length <= len(data) - pos:
            raise ValueError(f"Invalid packet length {length} at {pos-8}")
        yield data[pos:pos+length], final
        pos += length


def compare(expected, actual, settings, start, failures):
    for frame, (a, b) in enumerate(zip(expected, actual), start):
        if a == b:
            continue
        offset = next((i for i, pair in enumerate(zip(a[0], b[0])) if pair[0] != pair[1]),
                      min(len(a[0]), len(b[0])))
        failures.append(f"Frame {frame}, {settings}: first differing byte {offset}, "
                        f"sizes {len(a[0])}/{len(b[0])}, final ranges {a[1]:08x}/{b[1]:08x}")
        break
    if len(expected) != len(actual):
        failures.append(f"Frame count differs for {settings}: {len(expected)}/{len(actual)}")


failures = []
with tempfile.TemporaryDirectory() as tmp:
    directory = Path(tmp)
    lookahead = directory / "lookahead.pcm"
    lookahead.write_bytes(args.pcm.read_bytes() * 4)
    long_input = directory / "long.pcm"
    long_input.write_bytes(args.pcm.read_bytes() * 5)
    cases = []
    if args.fixed:
        for channels in [1, 2]:
            for duration in ["2.5", "5", "10", "20"]:
                for complexity in [0, 5, 10]:
                    options = ["-e", "restricted-lowdelay", "48000", str(channels), "96000",
                               "-framesize", duration, "-complexity", str(complexity)]
                    cases.extend([(args.pcm, options + ["-cbr"]), (args.pcm, options + ["-cvbr"]),
                                  (args.pcm, options)])
        for rate, band in [(8000, "NB"), (12000, "MB"), (16000, "WB"), (48000, "WB")]:
            for complexity in [0, 5, 10]:
                for channels, bitrate in [(1, 18000), (2, 24000)]:
                    options = ["-e", "voip", str(rate), str(channels), str(bitrate), "-bandwidth", band,
                               "-framesize", "20", "-complexity", str(complexity)]
                    cases.extend([(args.pcm, options), (args.pcm, options + ["-cbr"])])
    elif args.dred:
        for application, rate, fec in [("restricted-lowdelay", 96000, []), ("audio", 48000, []),
                                       ("voip", 32000, []), ("voip", 40000, ["-inbandfec"])]:
            for duration in [20, 40, 60, 80, 100, 120]:
                options = ["-e", application, "48000", "2", str(rate), "-framesize", str(duration),
                           "-dred", "20", "-loss", "20", *fec]
                cases.extend([(args.pcm, options), (args.pcm, options + ["-cbr"])])
    else:
        for application, rate in [("restricted-lowdelay", 96000), ("voip", 20000), ("audio", 32000)]:
            options = ["-e", application, "48000", "2", str(rate), "-framesize", "20"]
            cases.extend([(args.pcm, options + ["-cbr"]), (args.pcm, options + ["-cvbr"]),
                          (lookahead, options + ["-cbr", "-delayed-decision"])])
        for duration in [40, 60, 80, 100, 120]:
            for application, bandwidth, rate, fec in [
                ("restricted-lowdelay", "FB", 96000, []), ("audio", "FB", 32000, []),
                ("voip", "WB", 20000, []),
                ("voip", "WB", 32000, ["-inbandfec", "-loss", "25"]),
            ]:
                options = ["-e", application, "48000", "2", str(rate), "-bandwidth", bandwidth, "-framesize", str(duration), *fec]
                cases.extend([(long_input, options), (long_input, options + ["-cbr"])])
    for pcm, options in cases:
        outputs = []
        for i, executable in enumerate([args.reference, args.swift]):
            output = directory / f"{i}.bit"
            result = subprocess.run([executable, *options, pcm, output], capture_output=True)
            if result.returncode:
                raise SystemExit(f"Encoder failed with {options}: {result.stderr.decode()}")
            outputs.append(list(records(output)))
        compare(*outputs, " ".join(options), 0, failures)
if args.transitions:
    expected, actual = (list(records(file)) for file in args.transitions)
    for index, (mode, bitrate) in enumerate([("SILK", 20000), ("hybrid", 32000), ("CELT", 96000), ("SILK", 24000)]):
        start = 12*index
        for label, stream in [("reference", expected), ("Swift", actual)]:
            # The first packet may still use the previous mode during a transition.
            for frame, (packet, _) in enumerate(stream[start+1:start+12], start+1):
                actual_mode = "CELT" if packet[0] >= 128 else "hybrid" if packet[0] >= 96 else "SILK"
                if actual_mode != mode:
                    failures.append(f"Frame {frame}, {label} signalled {actual_mode}, expected {mode}")
                    break
        compare(expected[start:start+12], actual[start:start+12],
                f"transition to {mode}, 48 kHz stereo, {bitrate} bit/s, 20 ms VBR", start, failures)
    if len(expected) != 48 or len(actual) != 48:
        failures.append("Transition corpus must contain exactly 48 frames")
if failures:
    raise SystemExit("\n".join(failures))
