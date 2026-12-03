/* Seeded 16 kHz wideband SILK corpus. Each record uses the release demo format. */
#include "opus.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void word(uint32_t value) {
    for (int shift=24; shift>=0; shift-=8) assert(putchar((value>>shift)&255)!=EOF);
}

int main(int argc, char **argv) {
    int varied = argc == 2 && !strcmp(argv[1],"--long-fec");
    int fec = varied || (argc == 2 && !strcmp(argv[1],"--fec"));
    int reduced_dependency = argc == 2 && !strcmp(argv[1],"--reduced-dependency");
    int periodic = fec || reduced_dependency || (argc == 2 && !strcmp(argv[1],"--periodic"));
    if (argc != 1 && !periodic) return 2;
    for (int channels=1; channels<=2; channels++) for (int vbr=0; vbr<=1; vbr++) {
        for (int complexity=0; complexity<=10; complexity+=10) {
            int error;
            OpusEncoder *e=opus_encoder_create(16000,channels,OPUS_APPLICATION_AUDIO,&error);
            assert(e && !error && !opus_encoder_ctl(e,11002,1000));
            assert(!opus_encoder_ctl(e,OPUS_SET_BANDWIDTH(OPUS_BANDWIDTH_WIDEBAND)));
            assert(!opus_encoder_ctl(e,OPUS_SET_VBR(vbr)) && !opus_encoder_ctl(e,OPUS_SET_BITRATE(24000*channels)));
            assert(!opus_encoder_ctl(e,OPUS_SET_COMPLEXITY(complexity)));
            if (fec) {
                assert(!opus_encoder_ctl(e,OPUS_SET_INBAND_FEC(1)));
                assert(!opus_encoder_ctl(e,OPUS_SET_PACKET_LOSS_PERC(25)));
            }
            int state_bytes = opus_encoder_get_size(channels);
            OpusEncoder *copy = fec || reduced_dependency ? malloc(state_bytes) : NULL;
            assert(!(fec || reduced_dependency) || copy);
            uint32_t seed=42;
            int position=0;
            const int lengths[]={320,640,960,1280,1600,1920};
            for (int frame=0; frame<24; frame++) {
                if (reduced_dependency)
                    assert(!opus_encoder_ctl(e,OPUS_SET_PREDICTION_DISABLED(frame >= 8 && frame < 16)));
                const int samples=varied ? lengths[frame/4] : 320;
                opus_int16 pcm[3840]; unsigned char packet[1276]; opus_uint32 range;
                for (int i=0; i<channels*samples; i++) {
                    seed=1664525u*seed+1013904223u;
                    int noise=(int16_t)(seed>>16);
                    int time=position+i/channels;
                    pcm[i]=periodic ? 160*(time%109-54)+noise/12 : noise/2;
                }
                position+=samples;
                if (copy) memcpy(copy,e,state_bytes);
                int bytes=opus_encode(e,pcm,samples,packet,sizeof(packet));
                assert(bytes>0 && packet[0]<96 && !opus_encoder_ctl(e,OPUS_GET_FINAL_RANGE(&range)));
                if (copy) {
                    unsigned char duplicate[1276]; opus_uint32 copy_range;
                    assert(opus_encode(copy,pcm,samples,duplicate,sizeof(duplicate))==bytes);
                    assert(!memcmp(packet,duplicate,bytes));
                    assert(!opus_encoder_ctl(copy,OPUS_GET_FINAL_RANGE(&copy_range)) && range==copy_range);
                }
                word(bytes); word(range);
                assert(fwrite(packet,1,bytes,stdout)==(size_t)bytes);
            }
            free(copy);
            opus_encoder_destroy(e);
        }
    }
    return ferror(stdout);
}
