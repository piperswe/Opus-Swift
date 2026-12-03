/* Exercise generalized and SILK DTX, refresh frames, and return to active input. */
#include "opus.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(void) {
    const int rates[] = {8000,16000,48000};
    for (int r=0; r<3; r++) for (int complexity=0; complexity<=10; complexity+=10)
    for (int channels=1; channels<=2; channels++) for (int duration=10; duration<=20; duration+=10) {
        int rate=rates[r], samples=rate*duration/1000, error, state_size=opus_encoder_get_size(channels);
        OpusEncoder *encoder=opus_encoder_create(rate,channels,OPUS_APPLICATION_VOIP,&error);
        OpusEncoder *copy=malloc(state_size);
        assert(encoder && copy && !error);
        assert(!opus_encoder_ctl(encoder,OPUS_SET_BITRATE(24000*channels)));
        assert(!opus_encoder_ctl(encoder,OPUS_SET_VBR(1)));
        assert(!opus_encoder_ctl(encoder,OPUS_SET_DTX(1)));
        assert(!opus_encoder_ctl(encoder,OPUS_SET_COMPLEXITY(complexity)));
        uint32_t seed=42;
        for (int frame=0; frame<100; frame++) {
            opus_int16 pcm[1920];
            for (int i=0; i<samples*channels; i++) {
                seed=1664525u*seed+1013904223u;
                int noise=(int16_t)(seed>>16);
                pcm[i]=frame<6 || frame>=92 ? noise : frame<55 ? 0 : noise/4000;
            }
            memcpy(copy,encoder,state_size);
            unsigned char a[1276], b[1276];
            int n=opus_encode(encoder,pcm,samples,a,sizeof(a));
            int m=opus_encode(copy,pcm,samples,b,sizeof(b));
            assert(n>0 && n==m && !memcmp(a,b,n));
            int dtx,copy_dtx;
            assert(!opus_encoder_ctl(encoder,OPUS_GET_IN_DTX(&dtx)));
            assert(!opus_encoder_ctl(copy,OPUS_GET_IN_DTX(&copy_dtx)) && dtx==copy_dtx);
            opus_uint32 range;
            assert(!opus_encoder_ctl(encoder,OPUS_GET_FINAL_RANGE(&range)));
            if (n==1) assert(!range);
            if (fputc(2*dtx+(n==1),stdout)==EOF) return 1;
        }
        free(copy);
        opus_encoder_destroy(encoder);
    }
}
