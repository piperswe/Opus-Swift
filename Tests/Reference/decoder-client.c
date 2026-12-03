/* Exercise public OpusDecoder allocation, CTLs, and relocation on live audio.
   The differential transcript contains the documented controls and final ranges. */
#include "opus.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint32_t readword(unsigned char *b) {
    return ((uint32_t)b[0] << 24) | ((uint32_t)b[1] << 16) | ((uint32_t)b[2] << 8) | b[3];
}
int main(void) {
    const int rate = 48000, channels = 2;
    int bytes = opus_decoder_get_size(channels), error;
    OpusDecoder *owned = malloc(bytes), *copy = malloc(bytes);
    OpusDecoder *heap = opus_decoder_create(rate, channels, &error);
    assert(heap && owned && copy && error == OPUS_OK);
    assert(opus_decoder_init(owned, rate, channels) == OPUS_OK);
    assert(opus_decoder_ctl(heap, OPUS_SET_GAIN(65536)) == OPUS_BAD_ARG);
    assert(opus_decoder_ctl(heap, OPUS_SET_COMPLEXITY(7)) == OPUS_OK);
    assert(opus_decoder_ctl(heap, OPUS_GET_COMPLEXITY(&error)) == OPUS_OK && error == 7);
    assert(opus_decoder_ctl(heap, OPUS_SET_COMPLEXITY(0)) == OPUS_OK);
    unsigned char header[8], packet[1500];
    opus_int16 a[11520], b[11520];
    while (fread(header, 1, 8, stdin) == 8) {
        uint32_t n = readword(header);
        assert(n <= sizeof(packet) && fread(packet, 1, n, stdin) == n);
        int frames = opus_decoder_get_nb_samples(owned, packet, n);
        assert(frames > 0 && frames <= 5760);
        memcpy(copy, owned, bytes);
        assert(opus_decode(owned, packet, n, a, frames - 1, 0) == OPUS_BUFFER_TOO_SMALL);
        assert(opus_decode(owned, packet, n, a, frames, 0) == frames);
        assert(opus_decoder_ctl(owned, OPUS_RESET_STATE) == OPUS_OK);
        assert(opus_decode(copy, packet, n, b, frames, 0) == frames);
        assert(memcmp(a, b, sizeof(*a)*channels*frames) == 0);
        memcpy(owned, copy, bytes);
        assert(opus_decode(heap, packet, n, a, frames, 0) == frames);
        assert(memcmp(a, b, sizeof(*a)*channels*frames) == 0);
        opus_uint32 range;
        int pitch, bw, duration;
        assert(opus_decoder_ctl(copy, OPUS_GET_FINAL_RANGE(&range)) == 0 && range == readword(header + 4));
        assert(opus_decoder_ctl(copy, OPUS_GET_PITCH(&pitch)) == 0);
        assert(opus_decoder_ctl(copy, OPUS_GET_BANDWIDTH(&bw)) == 0);
        assert(opus_decoder_ctl(copy, OPUS_GET_LAST_PACKET_DURATION(&duration)) == 0);
        printf("%u %d %d %d\n", range, pitch, bw, duration);
    }
    opus_decoder_destroy(heap);
    free(owned);
    free(copy);
    return ferror(stdin);
}
