/* Generate one deterministic libopus 1.5.2 packet stream, including mode transitions.
   Each record uses opus_demo's big-endian length and final-range fields. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "opus.h"

static void word(uint32_t value, FILE *file) {
    for (int shift = 24; shift >= 0; shift -= 8)
        if (fputc((value >> shift) & 255, file) == EOF) exit(1);
}

int main(int argc, char **argv) {
    int mode_bandwidths = argc == 4 && !strcmp(argv[3], "--mode-bandwidths");
    if (argc != 3 && !mode_bandwidths) return 2;
    FILE *pcm = fopen(argv[1], "wb"), *bits = fopen(argv[2], "wb");
    if (!pcm || !bits) return 1;
    int error;
    OpusEncoder *encoder = opus_encoder_create(48000, 2, OPUS_APPLICATION_AUDIO, &error);
    if (!encoder || error != OPUS_OK) return 1;
    const int modes[] = {1000, 1001, 1002, 1000};
    const int bitrates[] = {20000, 32000, 96000, 24000};
    uint32_t seed = 42;
    for (int frame = 0; frame < 48; frame++) {
        int phase = frame / 12;
        /* Private control from src/opus_private.h in the pinned release. */
        if (opus_encoder_ctl(encoder, 11002, modes[phase]) ||
            opus_encoder_ctl(encoder, OPUS_SET_BITRATE(bitrates[phase]))) return 1;
        if (mode_bandwidths && opus_encoder_ctl(encoder, OPUS_SET_BANDWIDTH(
            modes[phase] == 1000 ? OPUS_BANDWIDTH_WIDEBAND : OPUS_BANDWIDTH_FULLBAND))) return 1;
        opus_int16 samples[1920];
        for (int i = 0; i < 1920; i++) {
            seed = seed * UINT32_C(1664525) + UINT32_C(1013904223);
            int saw = ((frame * 960 + i / 2) % 229 - 114) * 96;
            samples[i] = saw + (int)(seed >> 21) - 1024;
            uint16_t sample = (uint16_t)samples[i];
            if (fputc(sample & 255, pcm) == EOF || fputc(sample >> 8, pcm) == EOF) return 1;
        }
        unsigned char packet[1500];
        int length = opus_encode(encoder, samples, 960, packet, sizeof(packet));
        opus_uint32 range;
        if (length < 1 || opus_encoder_ctl(encoder, OPUS_GET_FINAL_RANGE(&range))) return 1;
        word((uint32_t)length, bits);
        word(range, bits);
        if (fwrite(packet, 1, length, bits) != (size_t)length) return 1;
    }
    opus_encoder_destroy(encoder);
    return fclose(bits) || fclose(pcm);
}
