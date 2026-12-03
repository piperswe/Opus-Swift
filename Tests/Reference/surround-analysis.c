/* Fingerprint the 1.5.2 surround analysis by channel and sample rate. */
#include "config.h"
#include "opus_private.h"
#include "modes.h"
#include "float_cast.h"
#include <math.h>
#include <stdint.h>
#include <stdio.h>

void surround_analysis(const CELTMode *, const void *, opus_val16 *, opus_val32 *, opus_val32 *,
                       int, int, int, int, opus_copy_channel_in_func, int);

static void copy(opus_val16 *dst, int step, const void *src, int channels,
                 int channel, int frames, void *unused) {
    const float *pcm = src;
    for (int i=0;i<frames;i++) {
#ifdef FIXED_POINT
        dst[i*step] = FLOAT2INT16(pcm[i*channels+channel]);
#else
        dst[i*step] = pcm[i*channels+channel];
#endif
    }
}

int main(void) {
    int error, rates[] = {8000,12000,16000,24000,48000};
    const CELTMode *mode = opus_custom_mode_create(48000,960,&error);
    if (!mode || error) return 1;
    for (int channels=3;channels<=8;channels++) for (int r=0;r<5;r++) {
        int durations[] = {1,2,4,8,16,24,32,40,48};
        opus_val32 overlap[8*120]={0}, emphasis[8]={0};
        opus_val16 mask[8*21];
        float pcm[8*5760];
        uint32_t seed=42, hash=2166136261u;
        for (int f=0;f<9;f++) {
            int frames = rates[r]/400*durations[f];
            for (int i=0;i<frames*channels;i++) {
                seed=1664525*seed+1013904223u;
                pcm[i]=(float)(int16_t)(seed>>16)/(32768*(1+i%channels));
            }
            surround_analysis(mode,pcm,mask,overlap,emphasis,frames,120,channels,rates[r],copy,0);
#ifdef FIXED_POINT
            for (int i=0;i<channels*21;i++) hash=(hash^(uint32_t)mask[i])*16777619u;
#else
            for (int i=0;i<channels*21;i++) hash=(hash^(uint32_t)(int)lrintf(mask[i]*256))*16777619u;
#endif
        }
        printf("%d %d %u\n",channels,rates[r],hash);
    }
}
