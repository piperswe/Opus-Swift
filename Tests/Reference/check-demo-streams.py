"""Check PCM and packet streaming against the release demo, including short reads."""
import os
import pathlib
import struct
import subprocess
import sys
import tempfile

reference, swift = map(pathlib.Path, sys.argv[1:3])
packets = pathlib.Path(sys.argv[3]).read_bytes()
pcm = b"".join(struct.pack("<h", (i * 171 % 32500) - 16250) for i in range(2 * 960 * 105))
cases = [
    (["-d", "48000", "2"], packets),
    (["-d", "48000", "2"], packets[:-3]),
    (["-e", "audio", "48000", "2", "64000"], pcm[:3840 * 2]),
    (["-e", "audio", "48000", "2", "64000", "-delayed-decision"], pcm),
    (["audio", "48000", "2", "64000", "-delayed-decision"], pcm),
    (["audio", "48000", "2", "64000", "-random_framesize"], pcm[:3840 * 5 + 5]),
    (["audio", "48000", "2", "64000"], pcm[:203]),
    (["audio", "48000", "2", "64000"], b""),
]

with tempfile.TemporaryDirectory() as directory:
    work = pathlib.Path(directory)
    source, output = work / "in", work / "out"
    fifo = work / "pipe"
    os.mkfifo(fifo)
    for args, data in cases:
        source.write_bytes(data)
        transcripts = []
        for tool in (reference, swift):
            saved = subprocess.run([tool, *args, source, output], capture_output=True, check=True)
            with (work / "streamed").open("wb") as sink:
                reader = subprocess.Popen(["cat", fifo], stdout=sink)
                try:
                    piped = subprocess.run([tool, *args, "/dev/stdin", fifo], input=data,
                                           capture_output=True, check=True, timeout=30)
                    if reader.wait(timeout=30):
                        raise SystemExit("Reading output pipe failed")
                finally:
                    if reader.poll() is None:
                        reader.kill()
                        reader.wait()
            streamed = (work / "streamed").read_bytes()
            if (saved.stderr, output.read_bytes()) != (piped.stderr, streamed):
                raise SystemExit(f"{tool} file and pipe results differ for {args} ({len(data)} input bytes)")
            transcripts.append((saved.stderr, len(streamed)))
        if transcripts[0] != transcripts[1]:
            raise SystemExit(f"C and Swift stream results differ for {args}: {transcripts}")
print(f"{len(cases)} opus_demo PCM and packet pipe comparisons matched")
