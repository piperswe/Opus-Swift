#include "config.h"
#include "celt/celt_decoder.c"
#include <stdio.h>
#include <stdint.h>

int main(void) {
    const int rates[]={8000,16000,32000,48000};
    for (int r=0;r<4;r++) {
        const OpusCustomMode *mode=opus_custom_mode_create(rates[r],rates[r]/100,NULL);
        if (!mode) return 1;
        uint32_t seed=42;
        for (int channels=1;channels<=2;channels++) {
            celt_sig pre[2]={0}, post[2]={0};
            for (int frame=0;frame<24;frame++) {
                int step=(frame%3)+1, n=240;
                opus_int16 input[480],output[480];
                celt_sig analysis[2][240], synthesis[2][240];
                celt_sig *planes[2]={synthesis[0],synthesis[1]};
                for (int i=0;i<n*channels/step;i++) {
                    seed=1664525u*seed+1013904223u;
                    input[i]=(int16_t)(seed>>16);
                }
                uint32_t hash=2166136261u;
                for (int ch=0;ch<channels;ch++) {
                    celt_preemphasis(input+ch,analysis[ch],n,channels,step,mode->preemph,&pre[ch],0);
                    for (int i=0;i<n;i++) {
                        hash=(hash^(uint32_t)analysis[ch][i])*16777619u;
                        seed=1664525u*seed+1013904223u;
                        synthesis[ch][i]=((int32_t)seed)>>4;
                    }
                }
                deemphasis(planes,output,n,channels,step,mode->preemph,post,0);
                for (int i=0;i<n*channels/step;i++) hash=(hash^(uint16_t)output[i])*16777619u;
                printf("%u %d %d %d %d\n",hash,pre[0],pre[1],post[0],post[1]);
            }
        }
        opus_custom_mode_destroy((OpusCustomMode*)mode);
    }
}
