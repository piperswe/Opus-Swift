/* Fingerprint eight consecutive 20 ms blocks at every SILK encoder rate pair. */
#include <stdio.h>
#include <stdint.h>
#include "resampler_private.h"

int main(void) {
    const int rates[] = {8, 12, 16, 24, 48};
    for (int i = 0; i < 5; i++) {
        for (int j = 0; j < 3; j++) {
            silk_resampler_state_struct state;
            int16_t in[960], out[320];
            uint32_t seed = 42, hash = 2166136261u;
            if (silk_resampler_init(&state, 1000*rates[i], 1000*rates[j], 1)) return 1;
            for (int k = 0; k < 8; k++) {
                for (int n = 0; n < 20*rates[i]; n++) {
                    seed = 1664525u * seed + 1013904223u;
                    in[n] = (int16_t)(seed >> 16);
                }
                if (silk_resampler(&state, out, in, 20*rates[i])) return 1;
                for (int n = 0; n < 20*rates[j]; n++) hash = (hash ^ (uint16_t)out[n]) * 16777619u;
            }
            printf("%d %d %08x\n", rates[i], rates[j], hash);
        }
    }
    return 0;
}
