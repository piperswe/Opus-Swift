/* Exercise the release encoder's internal gain and stereo window functions. */
#include "src/opus_encoder.c"
#include <stdint.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    const int rates[] = {8000,12000,16000,24000,48000};
    const int high_band[] = {-1,0,375,1100,2400,3200,11000,-1};
    const int widths[] = {16384,13000,2000,0,0,8192,16384,16384};
    const CELTMode *mode = opus_custom_mode_create(48000,960,NULL);
    if (!mode) return 1;
    for (int r=0; r<5; r++) for (int channels=1; channels<=2; channels++) {
        int rate=rates[r], previous_width=16384;
        opus_val16 previous_gain=Q15ONE;
        uint32_t seed=42;
        for (int f=0; f<8; f++) {
            opus_val16 samples[1920];
            int frames=(rate/400)<<(f%4);
            opus_val16 gain=high_band[f]<0 ? Q15ONE : Q15ONE-SHR32(celt_exp2(-high_band[f]*QCONST16(1.f/1024,10)),1);
            for (int i=0; i<frames*channels; i++) {
                seed=1664525u*seed+1013904223u;
                samples[i]=(int16_t)(seed>>16);
#ifndef FIXED_POINT
                samples[i] /= 32768.f;
#endif
            }
            if (gain<Q15ONE || previous_gain<Q15ONE)
                gain_fade(samples,samples,previous_gain,gain,mode->overlap,frames,channels,mode->window,rate);
            if (channels==2 && (widths[f]<16384 || previous_width<16384)) {
#ifdef FIXED_POINT
                int w1=previous_width==16384 ? Q15ONE : 2*previous_width;
                int w2=widths[f]==16384 ? Q15ONE : 2*widths[f];
#else
                float w1=previous_width/16384.f, w2=widths[f]/16384.f;
#endif
                stereo_fade(samples,samples,w1,w2,mode->overlap,frames,channels,mode->window,rate);
            }
            uint32_t hash=2166136261u;
            for (int i=0; i<frames*channels; i++) {
                uint32_t bits;
#ifdef FIXED_POINT
                float normalized=samples[i]/32768.f;
                memcpy(&bits,&normalized,sizeof(bits));
#else
                memcpy(&bits,samples+i,sizeof(bits));
#endif
                hash=(hash^bits)*16777619u;
            }
            printf("%d %d %d %d %d %08x\n",rate,channels,frames,high_band[f],widths[f],hash);
            previous_width=widths[f];
            previous_gain=gain;
        }
    }
    return 0;
}
