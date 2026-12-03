"""Capture the 200 seed-42 encoder settings and recovery draw counts from Opus 1.5.2."""

import argparse
from itertools import zip_longest
import os
from pathlib import Path
import struct
import subprocess
import tempfile


def records(stream):
    while marker := stream.read(1):
        if marker == b"S":
            yield "settings", [int(value) for value in stream.readline().split()]
        elif marker == b"P":
            length, final = struct.unpack(">II", stream.read(8))
            packet = stream.read(length)
            if len(packet) != length:
                raise ValueError("truncated encoder record")
            yield "packet", (packet, final)
        else:
            raise ValueError(f"unexpected encoder record {marker!r}")


def compare(reference, swift):
    fields = "rate channels app bitrate forced_channels vbr constrained complexity bandwidth signal fec loss lsb prediction_disabled dtx samples dred".split()
    settings = []
    profiles = frame = total = mismatches = differing_profiles = 0
    first_difference = True
    for expected, actual in zip_longest(records(reference), records(swift)):
        if expected is None or actual is None or expected[0] != actual[0]:
            raise ValueError("streams contain different numbers of settings or frames")
        if expected[0] == "settings":
            if expected != actual:
                raise ValueError(f"encoder settings differ at configuration {profiles+1}")
            settings = expected[1]
            profiles += 1
            frame, first_difference = 0, True
            continue
        if expected != actual:
            mismatches += 1
            if first_difference:
                differing_profiles += 1
                first_difference = False
                (a, ar), (b, br) = expected[1], actual[1]
                offset = next((i for i, pair in enumerate(zip(a, b)) if pair[0] != pair[1]), min(len(a), len(b)))
                difference = "identical packet bytes" if a == b else f"byte {offset}"
                controls = " ".join(f"{key}={value}" for key, value in zip(fields, settings))
                print(f"Configuration {profiles}, frame {frame}, {difference}, sizes {len(a)}/{len(b)}, "
                      f"final ranges {ar:08x}/{br:08x}, {controls}", flush=True)
        frame += 1
        total += 1
    if profiles != 200 or not total:
        raise ValueError(f"incomplete capture with {profiles} settings and {total} frames")
    print(f"{total-mismatches}/{total} packets and final ranges match. All frames match in "
          f"{profiles-differing_profiles}/{profiles} configurations.")
    return int(bool(mismatches))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path, help="built opus-1.5.2 directory")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--after-run-test1", action="store_true", help="capture the settings reached by the complete seed-42 encoder program")
    mode.add_argument("--compare-library", type=Path, metavar="NATIVE_BIN", help="compare all packets with the Swift OpusC library")
    args = parser.parse_args()
    reference = args.reference.resolve()
    source = (reference / "tests/test_opus_encode.c").read_text()
    call = "if(test_encode(enc, num_channels, frame_size, dec))"
    recovery = "if (dred_amount >= frame_size && (fast_rand()&1))"
    result = "return ret;"
    entry = "int main(int _argc, char **_argv)"
    if any(source.count(marker) != 1 for marker in (call, recovery, result, entry)):
        parser.error("expected the Opus 1.5.2 encoder test")

    if args.compare_library:
        dred = "#define ENABLE_DRED 1" in (reference / "config.h").read_text()
        fixture = "dred-encoder-settings.txt" if dred else "encoder-settings.txt"
        rows = (Path(__file__).resolve().parents[1] / "OpusTests/Fixtures" / fixture).read_text().splitlines()
        if len(rows) != 200:
            parser.error("the settings fixture must contain 200 records")
        draws = ",".join(str(int(row.split()[1])) for row in rows)
        driver = source.split(entry)[0].replace(call, """
            printf("S%d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d", sampling_rate, num_channels,
                application, bitrate, force_channel, vbr, vbr_constraint, complexity, max_bw, sig,
                inband_fec, pkt_loss, lsb_depth, pred_disabled, dtx, frame_size);
#ifdef ENABLE_DRED
            int duration;
            if (opus_encoder_ctl(enc, OPUS_GET_DRED_DURATION(&duration)) != OPUS_OK) test_failed();
            printf(" %d", duration);
#endif
            putchar(10);
        """ + call)
        driver = driver.replace("int samp_count = 0;", "static int profile; unsigned saved_z, saved_w;"
                                f"static const int draws[] = {{{draws}}}; int samp_count = 0;")
        music = "generate_music(inbuf, SSAMPLES/2);"
        driver = driver.replace(music, music + " saved_z = Rz; saved_w = Rw;")
        driver = driver.replace(result, "Rz = saved_z; Rw = saved_w; "
                                "for (int i=0; i<draws[profile]; i++) fast_rand(); profile++; " + result)
        decode = "out_samples = opus_decode(dec, packet, len, outbuf, MAX_FRAME_SAMP, 0);"
        driver = driver.replace(decode, """
            opus_uint32 final_range;
            if (opus_encoder_ctl(enc, OPUS_GET_FINAL_RANGE(&final_range)) != OPUS_OK) test_failed();
            putchar('P');
            for (int shift=24; shift>=0; shift-=8) putchar((len >> shift) & 255);
            for (int shift=24; shift>=0; shift-=8) putchar((final_range >> shift) & 255);
            if (fwrite(packet, 1, len, stdout) != (size_t)len) test_failed();
        """ + decode)
    else:
        # Observe each selected control just before the release encodes its test PCM.
        trace = """
             int controls[] = {sampling_rate, num_channels, application, bitrate,
                 force_channel, vbr, vbr_constraint, complexity, max_bw, sig,
                 inband_fec, pkt_loss, lsb_depth, pred_disabled, dtx, frame_size};
             uint32_t hash = 2166136261u;
             for (unsigned k = 0; k < sizeof(controls)/sizeof(controls[0]); k++)
                 hash = (hash ^ (uint32_t)controls[k]) * 16777619u;
    #ifdef ENABLE_DRED
             int duration;
             if (opus_encoder_ctl(enc, OPUS_GET_DRED_DURATION(&duration)) != OPUS_OK) test_failed();
             hash = (hash ^ (uint32_t)duration) * 16777619u;
    #endif
             printf("%08x ", (unsigned)hash);
        """
        driver = source.split(entry)[0].replace(call, trace + call)
        driver = driver.replace("int samp_count = 0;", "int samp_count = 0, recovery_draws = 0;")
        driver = driver.replace(recovery, "if (dred_amount >= frame_size) recovery_draws++;\n      " + recovery)
        driver = driver.replace(result, 'printf("%d\\n", recovery_draws);\n   ' + result)
    # main prints one random value before running the deterministic regressions and run_test1.
    if args.after_run_test1:
        driver = driver.replace("fprintf(stdout,", "fprintf(stderr,")
    prelude = "fast_rand(); run_test1(0);" if args.after_run_test1 else ""
    driver += f"int main(void) {{ Rz = Rw = 42; {prelude} fuzz_encoder_settings(5, 40); return 0; }}\n"
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory)
        (path / "controls.c").write_text(driver)
        includes = ["-I" + str(reference / name) for name in (".", "tests", "include", "silk", "celt", "dnn")]
        compiler = [os.environ.get("CC", "clang"), "-O2", "-ffp-contract=off", "-DHAVE_CONFIG_H", *includes]
        objects = []
        if "#define ENABLE_DRED 1" in (reference / "config.h").read_text():
            subprocess.run([*compiler, "-DDISABLE_NEON", "-U__SSE2__", "-U__AVX__", "-c",
                            str(reference / "dnn/nnet_default.c"), "-o", "scalar.o"], cwd=path, check=True)
            objects.append("scalar.o")
        subprocess.run([*compiler, "controls.c", *objects, str(reference / ".libs/libopus.a"), "-lm", "-o", "controls"],
                       cwd=path, check=True)
        if not args.compare_library:
            subprocess.run([str(path / "controls")], check=True)
            return 0
        library = args.compare_library.resolve()
        subprocess.run([*compiler, "controls.c", "-L"+str(library), "-lOpusC", "-Wl,-rpath,"+str(library),
                        "-lm", "-o", "swift-controls"], cwd=path, check=True)
        with tempfile.TemporaryFile() as expected, tempfile.TemporaryFile() as actual:
            subprocess.run([str(path / "controls")], stdout=expected, check=True)
            subprocess.run([str(path / "swift-controls")], stdout=actual, check=True)
            expected.seek(0)
            actual.seek(0)
            return compare(expected, actual)


if __name__ == "__main__":
    raise SystemExit(main())
