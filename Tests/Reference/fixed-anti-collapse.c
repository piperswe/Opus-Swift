/* Reference Q14 spectrum after CELT fills missing short blocks. */
#include "config.h"
#include "bands.h"
#include "modes.h"
#include <stdint.h>
#include <stdio.h>

int main(void) {
    const CELTMode *mode = opus_custom_mode_create(48000,960,NULL);
    uint32_t seed = 42;
    for (int lm=2; lm<=3; lm++) {
        for (int frame=0; frame<64; frame++) {
            int channels = 1+frame%2, size = mode->shortMdctSize << lm;
            celt_norm spectrum[2*960];
            unsigned char masks[42];
            opus_val16 energy[42], previous[42], prior[42];
            int pulses[21];
            for (int j=0; j<channels*size; j++) {
                seed = seed*1664525u + 1013904223u;
                spectrum[j] = (int32_t)seed >> 21;
            }
            for (int i=0; i<21; i++) {
                int width = (mode->eBands[i+1]-mode->eBands[i]) << lm;
                pulses[i] = width*((frame+i)%72);
                for (int ch=0; ch<2; ch++) {
                    int k=21*ch+i;
                    energy[k] = 7168-43*i;
                    previous[k] = energy[k]-((frame*803+i*347+ch*621)%20000);
                    prior[k] = previous[k]+(ch ? -1000 : 1234);
                    if (ch<channels) masks[i*channels+ch] = (frame*137+i*11+ch*53) & ((1<<(1<<lm))-1);
                }
            }
            anti_collapse(mode,spectrum,masks,lm,channels,size,0,21,energy,previous,prior,pulses,seed,0);
            uint32_t hash = 2166136261u;
            for (int j=0; j<channels*size; j++) hash = (hash^(uint16_t)spectrum[j])*16777619u;
            printf("%u\n",hash);
        }
    }
    return 0;
}
