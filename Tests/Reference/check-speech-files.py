"""Compare speech tool file handling with Opus 1.5.2."""
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import time

reference, swift = map(Path, sys.argv[1:])
with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    pcm, features = work / "speech", work / "features"
    pcm.write_bytes(b"".join(struct.pack("<h", i * 37 % 24000 - 12000) for i in range(1600)))
    subprocess.run([reference / "fargan_demo", "-features", pcm, features], check=True)

    target, alias, link = work / "output", work / "hard-link", work / "sym-link"
    target.touch()
    os.link(target, alias)
    link.symlink_to(target)
    fifo = work / "fifo"
    os.mkfifo(fifo)
    for program, mode, source in [
        ("fargan_demo", "-features", pcm), ("fargan_demo", "-addlpc", features),
        ("fargan_demo", "-fargan-synthesis", features), ("dump_data", "-test", pcm),
        ("dump_data", "-btest", pcm), ("dump_data", "-ptest", pcm),
    ]:
        for base in (reference, swift):
            tool = base / program
            regular = subprocess.run([tool, mode, source, work / "regular"], check=True, capture_output=True)
            expected = (work / "regular").read_bytes()
            assert expected
            target.write_bytes(expected + b"trailing data")
            linked = subprocess.run([tool, mode, source, link], check=True, capture_output=True)
            assert link.is_symlink() and alias.samefile(link) and alias.read_bytes() == expected, (tool, mode)
            assert (linked.stdout, linked.stderr) == (regular.stdout, regular.stderr)

            # Feed a partial first frame and finish with one trailing input byte.
            with (work / "streamed").open("wb") as sink, subprocess.Popen(["cat", fifo], stdout=sink) as reader:
                try:
                    with subprocess.Popen([tool, mode, "/dev/stdin", fifo], stdin=subprocess.PIPE,
                                          stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
                        try:
                            data = source.read_bytes()
                            process.stdin.write(data[:7])
                            process.stdin.flush()
                            time.sleep(0.05)
                            transcript = process.communicate(data[7:] + b"x", timeout=30)
                        finally:
                            if process.poll() is None:
                                process.kill()
                    assert process.returncode == 0 and transcript == (regular.stdout, regular.stderr), (tool, mode)
                    assert fifo.is_fifo() and reader.wait(timeout=30) == 0
                finally:
                    if reader.poll() is None:
                        reader.kill()
            assert (work / "streamed").read_bytes() == expected, (tool, mode)

    short = work / "short.s16"
    short.write_bytes(b"x")
    audio, audio_link = work / "audio", work / "audio-link"
    audio_link.symlink_to(audio)
    for mode in ("-train", "-btrain", "-ptrain"):
        for base in (reference, swift):
            target.write_bytes(b"previous features")
            audio.write_bytes(b"previous PCM")
            paths = [pcm, short, link] if mode == "-ptrain" else [short, link, audio_link]
            result = subprocess.run([base / "dump_data", mode, *paths], capture_output=True, timeout=30)
            assert (result.returncode, result.stdout, result.stderr) == (1, b"", b"error reading\n"), (base, mode)
            assert link.is_symlink() and alias.samefile(link) and alias.read_bytes() == b""
            assert audio_link.is_symlink()
            assert audio.read_bytes() == (b"previous PCM" if mode == "-ptrain" else b"")
print("All six speech demo modes preserve output links and match regular-file output on pipes")
print("All three training modes match output file handling and exit status on a short input")
