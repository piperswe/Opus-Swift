/* Fingerprint 20 ms 5.1 and 7.1 packets from the public multistream API. */
#include "opus_multistream.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>

int main(void) {
    for (int channels=6; channels<=8; channels+=2) for (int vbr=0; vbr<=1; vbr++) {
        int streams, coupled, error;
        unsigned char mapping[8], packet[8192];
        OpusMSEncoder *encoder = opus_multistream_surround_encoder_create(48000,channels,1,
            &streams,&coupled,mapping,OPUS_APPLICATION_RESTRICTED_LOWDELAY,&error);
        assert(encoder && !error);
        assert(!opus_multistream_encoder_ctl(encoder,OPUS_SET_BITRATE(64000*channels)));
        assert(!opus_multistream_encoder_ctl(encoder,OPUS_SET_VBR(vbr)));
        uint32_t seed=42;
        for (int frame=0; frame<10; frame++) {
            opus_int16 pcm[8*960];
            for (int i=0; i<960*channels; i++) {
                seed=1664525*seed+1013904223u;
                pcm[i]=(int16_t)(seed>>16)/(1+i%channels);
            }
            int n=opus_multistream_encode(encoder,pcm,960,packet,sizeof(packet));
            opus_uint32 range;
            assert(n>0 && !opus_multistream_encoder_ctl(encoder,OPUS_GET_FINAL_RANGE(&range)));
            uint32_t hash=2166136261u;
            for (int i=0;i<n;i++) hash=(hash^packet[i])*16777619u;
            printf("%d %d %d %d %u %u\n",channels,vbr,frame,n,hash,range);
        }
        opus_multistream_encoder_destroy(encoder);
    }
}
