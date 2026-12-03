/* Reproducible family-3 input for both projection encoder PCM entry points. */
#include "opus_projection.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>

int main(void) {
    static const int layouts[] = {4,6,9,11,16,18,25,27,36,38};
    unsigned char packet[32768];
    opus_int16 pcm[960*38];
    float floating[960*38];
    for (int k=0; k<10; k++) for (int use_float=0; use_float<2; use_float++) {
        int ch=layouts[k], streams, coupled, error;
        OpusProjectionEncoder *encoder=opus_projection_ambisonics_encoder_create(
            48000,ch,3,&streams,&coupled,OPUS_APPLICATION_RESTRICTED_LOWDELAY,&error);
        assert(encoder && error==OPUS_OK);
        assert(!opus_projection_encoder_ctl(encoder,OPUS_SET_BITRATE(ch*64000)));
        uint32_t seed=42;
        for (int frame=0; frame<12; frame++) {
            int count=120 << (frame%4);
            for (int i=0; i<count*ch; i++) {
                seed=1664525*seed+1013904223u;
                pcm[i]=(int16_t)(seed>>16);
                floating[i]=(pcm[i]+0.25f)/32768.f;
            }
            int n=use_float ? opus_projection_encode_float(encoder,floating,count,packet,sizeof(packet))
                            : opus_projection_encode(encoder,pcm,count,packet,sizeof(packet));
            opus_uint32 range;
            assert(n>0 && !opus_projection_encoder_ctl(encoder,OPUS_GET_FINAL_RANGE(&range)));
            for (int shift=24; shift>=0; shift-=8) putchar(((uint32_t)n >> shift) & 255);
            for (int shift=24; shift>=0; shift-=8) putchar((range >> shift) & 255);
            assert(fwrite(packet,1,n,stdout)==(size_t)n);
        }
        opus_projection_encoder_destroy(encoder);
    }
}
