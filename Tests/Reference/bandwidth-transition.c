/* Scalar output and state for the full bandwidth-switching filter sweep. */
#include "main.h"
#include <stdint.h>
#include <stdio.h>

int main(void) {
    silk_LP_state filter = {0};
    uint32_t seed = 42;
    for (int frame=0; frame<450; frame++) {
        if (frame==0) filter.mode = 1;
        if (frame==260 || frame==415) filter.mode = -2;
        if (frame==365) filter.mode = 1;
        int length = frame%2 ? 160 : 320;
        opus_int16 samples[320];
        for (int i=0; i<length; i++) {
            seed = 1664525u*seed+1013904223u;
            samples[i] = (int16_t)(seed>>16);
        }
        silk_LP_variable_cutoff(&filter,samples,length);
        uint32_t hash=2166136261u;
        for (int i=0; i<length; i++) hash=(hash^(uint16_t)samples[i])*16777619u;
        printf("%d %d %d %u\n",filter.transition_frame_no,filter.In_LP_State[0],filter.In_LP_State[1],hash);
    }
}
