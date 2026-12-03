/* Scalar CELT encoder band energies, Q10 logarithms and normalized bins. */
#include "config.h"
#include "bands.h"
#include "modes.h"
#include "quant_bands.h"
#include <stdint.h>
#include <stdio.h>

int main(void) {
    const CELTMode *mode = opus_custom_mode_create(48000,960,NULL);
    uint32_t seed = 42;
    for (int lm=0; lm<=3; lm++) for (int frame=0; frame<48; frame++) {
        int size = mode->shortMdctSize << lm;
        celt_sig bins[960];
        celt_norm normalized[960] = {0};
        celt_ener amplitude[21];
        opus_val16 logarithm[21];
        for (int j=0; j<size; j++) {
            seed = seed*1664525u+1013904223u;
            bins[j] = frame%12 == 0 ? 0 : ((int32_t)seed >> (4+frame%27));
        }
        compute_band_energies(mode,bins,amplitude,21,1,lm,0);
        if (frame%4 == 1) for (int i=2; i<21; i++) {
            amplitude[i] = IMAX(1,IMIN(amplitude[i],MULT16_32_Q15(3,amplitude[0])));
        }
        amp2Log2(mode,21,21,amplitude,logarithm,1);
        normalise_bands(mode,bins,normalized,amplitude,21,1,1<<lm);
        uint32_t hash = 2166136261u;
        for (int i=0; i<21; i++) {
            hash = (hash^(uint32_t)amplitude[i])*16777619u;
            hash = (hash^(uint16_t)logarithm[i])*16777619u;
        }
        for (int j=0; j<size; j++) hash = (hash^(uint16_t)normalized[j])*16777619u;
        printf("%u\n",hash);
    }
    return 0;
}
