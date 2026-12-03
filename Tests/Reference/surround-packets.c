/* Fingerprint all four CELT durations in the six surround layouts from the public multistream API. */
#include "opus_multistream.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static void write_u32(uint32_t value) {
    for (int shift=24; shift>=0; shift-=8) assert(putchar((value >> shift) & 255) != EOF);
}

int main(int argc, char **argv) {
    int binary = argc == 2 && !strcmp(argv[1], "--packets");
    if (argc != 1 && !binary) return 1;
    for (int channels=3; channels<=8; channels++) for (int vbr=0; vbr<=1; vbr++)
    for (int frames=120; frames<=960; frames*=2) {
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
            for (int i=0; i<frames*channels; i++) {
                seed=1664525*seed+1013904223u;
                pcm[i]=(int16_t)(seed>>16)/(1+i%channels);
            }
            int n=opus_multistream_encode(encoder,pcm,frames,packet,sizeof(packet));
            opus_uint32 range;
            assert(n>0 && !opus_multistream_encoder_ctl(encoder,OPUS_GET_FINAL_RANGE(&range)));
            if (binary) {
                write_u32((uint32_t)n);
                write_u32(range);
                assert(fwrite(packet, 1, n, stdout) == (size_t)n);
                continue;
            }
            uint32_t hash=2166136261u;
            for (int i=0;i<n;i++) hash=(hash^packet[i])*16777619u;
            printf("%d %d %d %d %d %u %u\n",channels,vbr,frames,frame,n,hash,range);
        }
        opus_multistream_encoder_destroy(encoder);
    }
}
