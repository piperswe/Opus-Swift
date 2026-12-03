/* 8 kHz mono encoder histories using silence and deterministic PCM. */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "opus.h"

static void write_word(uint32_t value) {
    for (int shift = 24; shift >= 0; shift -= 8) assert(putchar((value >> shift) & 255) != EOF);
}

int main(int argc, char **argv) {
    int rate_switch = argc == 2 && strcmp(argv[1], "--rate-switch") == 0;
    if (argc != 1 && !rate_switch) return 1;
    int error;
    OpusEncoder *encoder = opus_encoder_create(8000, 1, OPUS_APPLICATION_AUDIO, &error);
    assert(encoder && error == OPUS_OK);
    assert(opus_encoder_ctl(encoder, OPUS_SET_BITRATE(64000)) == OPUS_OK);
    assert(opus_encoder_ctl(encoder, OPUS_SET_COMPLEXITY(9)) == OPUS_OK);
    assert(opus_encoder_ctl(encoder, OPUS_SET_LSB_DEPTH(8)) == OPUS_OK);
    assert(opus_encoder_ctl(encoder, OPUS_SET_VBR(1)) == OPUS_OK);
    assert(opus_encoder_ctl(encoder, OPUS_SET_VBR_CONSTRAINT(1)) == OPUS_OK);
    uint32_t seed = 42;
    for (int frame = 0; frame < (rate_switch ? 96 : 300); frame++) {
        int samples = 40;
        if (rate_switch) {
            const int long_frames[] = {640, 800, 960};
            int short_frame = frame % 8 < 4;
            samples = short_frame ? 20 : long_frames[(frame / 8) % 3];
            assert(opus_encoder_ctl(encoder, OPUS_SET_BITRATE(short_frame ? OPUS_BITRATE_MAX : 6000)) == OPUS_OK);
        }
        opus_int16 pcm[960];
        for (int i = 0; i < samples; i++) {
            seed = seed * 1664525u + 1013904223u;
            pcm[i] = !rate_switch && frame % 75 < 25 ? 0 : (opus_int16)(seed >> 16);
        }
        unsigned char packet[1500];
        opus_uint32 range;
        int length = opus_encode(encoder, pcm, samples, packet, sizeof(packet));
        assert(length > 0 && opus_encoder_ctl(encoder, OPUS_GET_FINAL_RANGE(&range)) == OPUS_OK);
        write_word(length);
        write_word(range);
        assert(fwrite(packet, 1, length, stdout) == (size_t)length);
    }
    opus_encoder_destroy(encoder);
    return 0;
}
