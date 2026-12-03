/* Filter fingerprints from the static release encoder functions, with persistent state. */
#include "src/opus_encoder.c"
#include <stdint.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    const int rates[] = {8000,12000,16000,24000,48000};
    const int cutoffs[] = {60,60,74,100,82,60,63,95};
    for (int r=0;r<5;r++) for (int ch=1;ch<=2;ch++) for (int voice=0;voice<=1;voice++) {
        uint32_t seed=42;
        opus_val32 state[4]={0};
        for (int f=0;f<8;f++) {
            opus_val16 samples[1920];
            const int frames=(rates[r]/400) << (f%4);
            for (int i=0;i<frames*ch;i++) {
                seed=1664525u*seed+1013904223u;
                opus_int16 x=(int16_t)(seed>>16);
#ifdef FIXED_POINT
                samples[i]=x;
#else
                samples[i]=x*(1.f/32768.f);
#endif
            }
            if (voice) hp_cutoff(samples,cutoffs[f],samples,state,frames,ch,rates[r],0);
            else dc_reject(samples,3,samples,state,frames,ch,rates[r]);
            uint32_t hash=2166136261u, word;
            for (int i=0;i<frames*ch;i++) {
#ifdef FIXED_POINT
                word=(uint16_t)samples[i];
#else
                memcpy(&word,samples+i,sizeof(word));
#endif
                hash=(hash^word)*16777619u;
            }
            printf("%u",hash);
            for (int i=0;i<4;i++) {
                memcpy(&word,state+i,sizeof(word));
                printf(" %u",word);
            }
            putchar('\n');
        }
    }
    return ferror(stdout);
}
