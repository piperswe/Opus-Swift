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
        float previous_gain=1;
        uint32_t seed=42;
        for (int f=0; f<8; f++) {
            float samples[1920];
            int frames=(rate/400)<<(f%4);
            float gain=high_band[f]<0 ? 1 : Q15ONE-SHR32(celt_exp2(-high_band[f]*QCONST16(1.f/1024,10)),1);
            for (int i=0; i<frames*channels; i++) {
                seed=1664525u*seed+1013904223u;
                samples[i]=(int16_t)(seed>>16)/32768.f;
            }
            if (gain<1 || previous_gain<1)
                gain_fade(samples,samples,previous_gain,gain,mode->overlap,frames,channels,mode->window,rate);
            if (channels==2 && (widths[f]<16384 || previous_width<16384))
                stereo_fade(samples,samples,previous_width/16384.f,widths[f]/16384.f,mode->overlap,frames,channels,mode->window,rate);
            uint32_t hash=2166136261u;
            for (int i=0; i<frames*channels; i++) {
                uint32_t bits;
                memcpy(&bits,samples+i,sizeof(bits));
                hash=(hash^bits)*16777619u;
            }
            printf("%d %d %d %d %d %08x\n",rate,channels,frames,high_band[f],widths[f],hash);
            previous_width=widths[f];
            previous_gain=gain;
        }
    }
    return 0;
}
