"""Compare every signed PCM sample across CELT packet losses and resumed audio."""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

reference, swift, pcm = map(Path, sys.argv[1:4])
with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    packet, trace = work / "source.bit", work / "loss.txt"
    for channels in (1, 2):
        for duration in ("2.5", "5", "10", "20"):
            subprocess.run([reference, "-e", "restricted-lowdelay", "48000", str(channels), "96000",
                            "-cbr", "-framesize", duration, pcm, packet], check=True, capture_output=True)
            data = packet.read_bytes()
            count, position = 0, 0
            while position < len(data):
                position += 8 + struct.unpack_from(">I", data, position)[0]
                count += 1
            for name, loss in [
                ("no loss", lambda i: False),
                ("isolated losses", lambda i: i % 11 == 5),
                ("short bursts", lambda i: 6 <= i % 23 < 10),
                ("extended losses", lambda i: 6 <= i % 70 < 53),
            ]:
                trace.write_text("\n".join(str(int(loss(i))) for i in range(count)))
                decoded = []
                for tool, output in [(reference, work / "reference.pcm"), (swift, work / "swift.pcm")]:
                    subprocess.run([tool, "-d", "48000", str(channels), "-lossfile", trace,
                                    packet, output], check=True, capture_output=True)
                    decoded.append(output.read_bytes())
                a, b = decoded
                if a != b:
                    offset = next((i for i, (x,y) in enumerate(zip(a,b)) if x != y), min(len(a),len(b)))
                    raise SystemExit(f"{name}, {duration} ms, {channels} channels: PCM differs at sample {offset//2}")
print("32 fixed-point CELT decodes matched every PCM sample, including recovery after loss")
