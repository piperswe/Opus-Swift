"""Compare custom-mode command-line diagnostics and loopback PCM."""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

reference, swift = map(Path, sys.argv[1:3])
fixed = "#define FIXED_POINT 1" in (reference.parent/"config.h").read_text()
with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    source, target = root/"in", root/"out"
    source.write_bytes(b"")
    cases = [[], ["x"], ["x","2","120","40",source,target],
             ["48000","3","120","40",source,target], ["48000","1","120","1276",source,target],
             ["48000","1","120","40",root/"missing",target], ["48000","2","120","40",source,root/"missing"/"out"]]
    def invoke(exe, args):
        target.unlink(missing_ok=True)
        completed = subprocess.run(["opus_custom_demo", *args], executable=exe, capture_output=True)
        return (completed.returncode, completed.stdout, completed.stderr,
                target.read_bytes() if target.exists() else None)
    for args in cases:
        outputs = [invoke(exe, args) for exe in (reference, swift)]
        if outputs[0] != outputs[1]:
            raise SystemExit(f"custom mode arguments {args}: {outputs}")
    count = 0
    for rate, frame in [(8000,80), (44100,256), (48000,960), (96000,960)]:
        for channels in [1,2]:
            samples = ((i*911)%15001-7500 for i in range(14*frame*channels+3))
            source.write_bytes(b"".join(struct.pack("<h", sample) for sample in samples))
            options = [[], ["0"], ["11"], ["5","0"]]
            if fixed:
                options.append(["5","400"])
            for option in options:
                args = [str(rate), str(channels), str(frame), "90", *option, source, target]
                a, b = [invoke(exe, args) for exe in (reference, swift)]
                if a[:3] != b[:3] or a[0] or len(a[3]) != len(b[3]):
                    raise SystemExit(f"{args}: exit or output mismatch {a[:3]} vs {b[:3]}")
                diff = max(abs(x[0]-y[0]) for x,y in zip(*(struct.iter_unpack("<h", result[3]) for result in (a,b))))
                if diff > (0 if fixed else 1):
                    raise SystemExit(f"{args}: maximum PCM difference {diff}")
                count += 1
print(f"{len(cases)} custom-mode argument cases and {count} loopbacks matched")
