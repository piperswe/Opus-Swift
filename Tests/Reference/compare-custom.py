"""Cross-decode custom modes. The C client checks ranges and copies on every frame."""
import struct
import subprocess
import sys
import tempfile

codecs = sys.argv[1:]
modes = [(48000, 960), (44100, 256), (44100, 512), (32000, 320), (16000, 160),
         (8000, 80), (96000, 960), (48000, 192), (64000, 640), (22050, 120)]
for rate, size in modes:
    for channels in [1, 2]:
        args = [str(rate), str(channels), str(size)]
        controlled = [subprocess.check_output([codec, "--controls", *args], timeout=120) for codec in codecs]
        if controlled[0] != controlled[1]:
            raise ValueError(f"Custom encoder control sequence differs at {args}")
        for encoder in codecs:
            with tempfile.TemporaryFile() as packets:
                subprocess.run([encoder, "-e", *args], stdout=packets, check=True, timeout=120)
                outputs = []
                for decoder in codecs:
                    packets.seek(0)
                    outputs.append(subprocess.check_output([decoder, "-d", *args], stdin=packets, timeout=120))
            if len(outputs[0]) != len(outputs[1]) or len(outputs[0]) != 15*size*channels*2:
                raise ValueError(f"Incorrect PCM length for {args}")
            delta = max(abs(a[0]-b[0]) for a,b in zip(*(struct.iter_unpack("<h", data) for data in outputs)))
            if delta > 1:
                raise ValueError(f"{args}: maximum PCM difference {delta}")
print("960 custom control packets and 40 custom-mode cross-decoding comparisons passed")
