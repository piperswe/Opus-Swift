/* Replay the 48 kHz stereo VoIP frame sequence selected by the Linux demo. */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include "opus.h"

static void word(uint32_t value) {
    for (int shift=24; shift>=0; shift-=8) assert(putchar((value>>shift)&255)!=EOF);
}

int main(void) {
    int err, position=0;
    OpusEncoder *encoder=opus_encoder_create(48000,2,OPUS_APPLICATION_VOIP,&err);
    assert(encoder && err==OPUS_OK);
    assert(!opus_encoder_ctl(encoder,OPUS_SET_BITRATE(32000)));
    assert(!opus_encoder_ctl(encoder,OPUS_SET_COMPLEXITY(10)));
    assert(!opus_encoder_ctl(encoder,OPUS_SET_LSB_DEPTH(16)));
    assert(!opus_encoder_ctl(encoder,OPUS_SET_VBR_CONSTRAINT(0)));
    for (int frame=0; frame<61; frame++) {
        /* OPUS_SET_FORCE_MODE(MODE_CELT_ONLY), from src/opus_private.h. */
        if (frame==16) assert(!opus_encoder_ctl(encoder,11002,1002));
        int size=frame<17 ? 960 : frame<53 ? 120 : 480;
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
