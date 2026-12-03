"""Extract 1.5.2 neural model assets from the official dump and lossgen table."""
from pathlib import Path
import re
import struct
import sys

upstream, blob, dest = map(Path, sys.argv[1:])
data = blob.read_bytes()
boundaries = {}
off = 0
while off < len(data):
    magic, version, _, size, padded, raw = struct.unpack_from("<4s4i44s", data, off)
    assert magic == b"DNNw" and version == 0 and 0 < size <= padded <= len(data)-off-64
    name = raw.split(b"\0", 1)[0].decode()
    boundaries[name] = off
    off += 64 + padded
starts = [0, boundaries["enc_dense1_weights_float"], boundaries["lace_pitch_embedding_weights_float"], len(data)]
for i, model in enumerate(["DeepPLC", "DRED", "OSCE"]):
    (dest / ("Opus" + model + "Weights") / "weights.bin").write_bytes(data[starts[i]:starts[i+1]])

text = (upstream / "dnn/lossgen_data.c").read_text()
output = bytearray()
for kind, name, count, body in re.findall(r"static const (float|opus_int8) (\w+)\[(\d+)\] = \{(.*?)\};", text, re.S):
    floats = kind == "float"
    values = [(float if floats else int)(v.strip()) for v in body.split(",") if v.strip()]
    assert len(values) == int(count)
    payload = struct.pack("<" + str(len(values)) + ("f" if floats else "b"), *values)
    padded = (len(payload)+63)//64*64
    output.extend(struct.pack("<4s4i44s", b"DNNw", 0, 0 if floats else 3, len(payload), padded, name.encode()))
    output.extend(payload)
    output.extend(bytes(padded-len(payload)))
(dest / "lossgen_demo" / "lossgen.bin").write_bytes(output)
