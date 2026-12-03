"""Compare file creation, packet output and diagnostics against repacketizer_demo."""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

reference, swift = map(Path, sys.argv[1:])
with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    source, target = root / "source", root / "target"
    good = struct.pack(">II", 2, 42) + bytes([0x80, 1])
    cases = [
        ([], b""), ([source], b""), (["-unknown", source, target], good),
        ([root / "missing", target], b""), ([source, root / "missing" / "out"], b""),
        (["-merge", source, target], good),
    ]
    for value in ["0", "-1", "49", "48", "abc", "2suffix"]:
        cases.append((["-merge", value, source, target], good*3))
    for payload in [b"", b"\x00", struct.pack(">I", 1501), struct.pack(">I", 0xffffffff),
                    good[:6], good[:-1], bytes(8), good, good*3, good+struct.pack(">II", 1, 10)+b"\x03"]:
        for options in [[], ["-merge", "2"], ["-split"]]:
            cases.append(([*options, source, target], payload))
    for args, payload in cases:
        source.write_bytes(payload)
        outputs = []
        for exe in (reference, swift):
            target.unlink(missing_ok=True)
            result = subprocess.run(["repacketizer_demo", *args], executable=exe, capture_output=True)
            outputs.append((result.returncode, result.stdout, result.stderr,
                            target.read_bytes() if target.exists() else None))
        if outputs[0] != outputs[1]:
            raise SystemExit(f"arguments {args}, {len(payload)} input bytes: {outputs}")
print(f"{len(cases)} repacketizer command-line cases matched")
