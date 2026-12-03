/* Release fixtures for channel, frame size and bandwidth transitions. */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "opus.h"

static void word(uint32_t value) {
    for (int shift=24; shift>=0; shift-=8) assert(putchar((value>>shift)&255)!=EOF);
}

static int bandwidth_transition(void) {
    int error;
    OpusEncoder *encoder = opus_encoder_create(16000, 2, OPUS_APPLICATION_RESTRICTED_LOWDELAY, &error);
    assert(encoder && error == OPUS_OK);
    assert(!opus_encoder_ctl(encoder, OPUS_SET_BITRATE(56000)));
    assert(!opus_encoder_ctl(encoder, OPUS_SET_VBR(0)));
    assert(!opus_encoder_ctl(encoder, OPUS_SET_FORCE_CHANNELS(2)));
    uint32_t seed = 42;
    for (int frame = 0; frame < 32; frame++) {
        int bandwidth = frame >= 8 && frame < 24 ? OPUS_BANDWIDTH_NARROWBAND : OPUS_BANDWIDTH_WIDEBAND;
        assert(!opus_encoder_ctl(encoder, OPUS_SET_BANDWIDTH(bandwidth)));
        opus_int16 pcm[160];
        for (int i = 0; i < 160; i++) {
            seed = seed * 1664525u + 1013904223u;
            pcm[i] = (int)(seed >> 16) - 32768;
        }
        unsigned char packet[1500];
        int size = opus_encode(encoder, pcm, 80, packet, sizeof(packet));
        opus_uint32 range;
        assert(size > 0 && !opus_encoder_ctl(encoder, OPUS_GET_FINAL_RANGE(&range)));
        word(size);
        word(range);
        assert(fwrite(packet, 1, size, stdout) == (size_t)size);
    }
    opus_encoder_destroy(encoder);
    return 0;
}

int main(int argc, char **argv) {
    if (argc == 2 && !strcmp(argv[1], "--bandwidth")) return bandwidth_transition();
    int intensity = argc == 2 && !strcmp(argv[1],"--intensity");
    if (argc != 1 && !intensity) return 1;
    int err, position=0;
    OpusEncoder *encoder=opus_encoder_create(intensity ? 16000 : 48000,2,intensity ? OPUS_APPLICATION_RESTRICTED_LOWDELAY : OPUS_APPLICATION_VOIP,&err);
    assert(encoder && err==OPUS_OK);
    assert(!opus_encoder_ctl(encoder,OPUS_SET_BITRATE(intensity ? 12000 : 32000)));
    assert(!opus_encoder_ctl(encoder,OPUS_SET_COMPLEXITY(10)));
    assert(!opus_encoder_ctl(encoder,OPUS_SET_LSB_DEPTH(16)));
    assert(!opus_encoder_ctl(encoder,OPUS_SET_VBR_CONSTRAINT(0)));
    if (intensity) {
        assert(!opus_encoder_ctl(encoder,OPUS_SET_VBR(0)));
        assert(!opus_encoder_ctl(encoder,OPUS_SET_FORCE_CHANNELS(2)));
    }
    for (int frame=0; frame<61; frame++) {
        /* OPUS_SET_FORCE_MODE(MODE_CELT_ONLY), from src/opus_private.h. */
        if (intensity && frame==16) assert(!opus_encoder_ctl(encoder,OPUS_SET_FORCE_CHANNELS(1)));
        if (intensity && frame==32) {
            assert(!opus_encoder_ctl(encoder,OPUS_SET_BITRATE(16400)));
            assert(!opus_encoder_ctl(encoder,OPUS_SET_FORCE_CHANNELS(2)));
        }
        if (!intensity && frame==16) assert(!opus_encoder_ctl(encoder,11002,1002));
        int size=intensity ? 320 : frame<17 ? 960 : frame<53 ? 120 : 480;
        opus_int16 pcm[1920];
        for (int i=0; i<2*size; i++,position++)
            pcm[i]=position<48000 ? (position*117+position/2*17)%32000-16000 : 0;
        unsigned char packet[1500];
        int len=opus_encode(encoder,pcm,size,packet,sizeof(packet));
        opus_uint32 range;
        assert(len>0 && !opus_encoder_ctl(encoder,OPUS_GET_FINAL_RANGE(&range)));
        word(len); word(range);
        assert(fwrite(packet,1,len,stdout)==(size_t)len);
    }
    opus_encoder_destroy(encoder);
    return 0;
}
