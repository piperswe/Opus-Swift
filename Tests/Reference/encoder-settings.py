"""Capture the 200 seed-42 encoder settings and recovery draw counts from Opus 1.5.2."""

import argparse
import os
from pathlib import Path
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path, help="built opus-1.5.2 directory")
    reference = parser.parse_args().reference.resolve()
    source = (reference / "tests/test_opus_encode.c").read_text()
    call = "if(test_encode(enc, num_channels, frame_size, dec))"
    recovery = "if (dred_amount >= frame_size && (fast_rand()&1))"
    result = "return ret;"
    entry = "int main(int _argc, char **_argv)"
    if any(source.count(marker) != 1 for marker in (call, recovery, result, entry)):
        parser.error("expected the Opus 1.5.2 encoder test")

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
    driver += "int main(void) { Rz = Rw = 42; fuzz_encoder_settings(5, 40); return 0; }\n"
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
        subprocess.run([str(path / "controls")], check=True)


if __name__ == "__main__":
    main()
