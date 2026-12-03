/* Change DRED duration on a running encoder and copy it while DRED is disabled. */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "opus.h"

static void word(uint32_t value) {
    for (int shift = 24; shift >= 0; shift -= 8) assert(putchar((value >> shift) & 255) != EOF);
}

int main(void) {
    int error;
    OpusEncoder *encoder = opus_encoder_create(16000, 1, OPUS_APPLICATION_AUDIO, &error);
    assert(encoder && error == OPUS_OK);
    assert(opus_encoder_ctl(encoder, OPUS_SET_BITRATE(64000)) == OPUS_OK);
    assert(opus_encoder_ctl(encoder, OPUS_SET_PACKET_LOSS_PERC(20)) == OPUS_OK);
    assert(opus_encoder_ctl(encoder, OPUS_SET_DRED_DURATION(20)) == OPUS_OK);
    for (int frame = 0; frame < 64; frame++) {
        if (frame == 14 || frame == 29) assert(opus_encoder_ctl(encoder, OPUS_SET_DRED_DURATION(0)) == OPUS_OK);
        if (frame == 18 || frame == 29) assert(opus_encoder_ctl(encoder, OPUS_SET_DRED_DURATION(20)) == OPUS_OK);
        if (frame == 16) {
            int size = opus_encoder_get_size(1);
            OpusEncoder *copy = malloc(size);
            assert(copy);
            memcpy(copy, encoder, size);
            opus_encoder_destroy(encoder);
            encoder = copy;
        }
        if (frame == 48) {
            int duration;
            assert(opus_encoder_ctl(encoder, OPUS_RESET_STATE) == OPUS_OK);
            assert(opus_encoder_ctl(encoder, OPUS_GET_DRED_DURATION(&duration)) == OPUS_OK && duration == 0);
        }
        if (frame == 56) assert(opus_encoder_ctl(encoder, OPUS_SET_DRED_DURATION(20)) == OPUS_OK);
        opus_int16 pcm[320];
        for (int i = 0; i < 320; i++) pcm[i] = ((frame * 320 + i) % 111 - 55) * 243;
        unsigned char packet[1276];
        int length = opus_encode(encoder, pcm, 320, packet, sizeof(packet));
        opus_uint32 range;
        assert(length > 0 && opus_encoder_ctl(encoder, OPUS_GET_FINAL_RANGE(&range)) == OPUS_OK);
        word(length);
        word(range);
        assert(fwrite(packet, 1, length, stdout) == (size_t)length);
    }
    free(encoder); /* The live copy at frame 16 uses caller-owned storage. */
    return 0;
}
