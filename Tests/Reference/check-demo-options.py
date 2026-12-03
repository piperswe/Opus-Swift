"""Check CLI arguments, diagnostics, file-open order and exit status."""
from pathlib import Path
import subprocess
import sys
import tempfile

reference, swift = map(Path, sys.argv[1:])
with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    source, target = work/"input.pcm", work/"out"
    source.write_bytes(bytes(3840))
    valid = ["-e","audio","48000","2","32000"]
    bad_output = work/"absent"/"out"
    cases = [
        [], ["-e"], ["-d","44100","1",source,target], ["-d","48000","3",source,target],
        ["-e","speech","48000","2","32000",source,target], [*valid,"-unknown",source,target],
        ["-d","48000","1","-unknown",source,target], [*valid,"-dec_complexity","4",source,target],
        [*valid,"-framesize","1",source,target], [*valid,"-bandwidth","wide",source,target],
        [*valid,"-max_payload","1501",source,target], [*valid,"-max_payload","0",source,target],
        [*valid,work/"missing",target], ["-d","48000","2",source,bad_output],
        [*valid,source,bad_output], [*valid,"-lossfile",work/"missing",source,target],
    ]
    for key in ["-cbr","-cvbr","-delayed-decision","-forcemono","-dtx","-random_framesize","-random_fec",
                "-silk8k_test","-silk12k_test","-silk16k_test","-hybrid24k_test","-hybrid48k_test",
                "-celt_test","-celt_hq_test"]:
        cases.append(["-d","48000","1",key,source,target])
    for key in ["-sweep","-sweep_max","-bandwidth","-max_payload","-framesize","-complexity"]:
        cases.append(["-d","48000","1",key,"3",source,target])
    for index, args in enumerate(cases):
        outputs = []
        for program in (reference,swift):
            target.unlink(missing_ok=True)
            result = subprocess.run(["opus_demo",*args], executable=program, capture_output=True)
            outputs.append((result.returncode,result.stdout,result.stderr,target.exists()))
        if outputs[0] != outputs[1]:
            raise ValueError(f"Argument case {index} {args}: C {outputs[0]!r}, Swift {outputs[1]!r}")
print(f"{len(cases)} opus_demo argument and file error cases matched")
