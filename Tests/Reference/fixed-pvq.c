/* Scalar pulse choices and split angles on signed Q14 spectral bins. */
#include "config.h"
#include "celt/vq.h"
#include <stdint.h>
#include <stdio.h>

int main(void) {
    uint32_t seed = 42;
    const int sizes[] = {2, 3, 4, 6, 8, 12, 16, 24, 32, 48, 96, 176};
    for (int frame = 0; frame < 1024; frame++) {
        int n = sizes[frame % 12], pulses = 1 + (frame * 13) % 127;
        int shift = 0;
        while ((1 << (2*shift)) < n) shift++;
        celt_norm x[176], y[176];
        for (int i = 0; i < n; i++) {
            seed = seed*1664525u+1013904223u;
            x[i] = ((int)(seed >> 17)-16384) >> (shift + frame/12%9);
            seed = seed*1664525u+1013904223u;
            y[i] = ((int)(seed >> 17)-16384) >> (shift + frame/6%9);
            if (frame%17 == 0) x[i] = 0;
            if (frame%11 == 0) y[i] = -x[i];
        }
        int split = stereo_itheta(x, y, 0, n, 0);
        int stereo = stereo_itheta(x, y, 1, n, 0);
        int vector[176];
        op_pvq_search_c(x, vector, pulses, n, 0);
        uint32_t hash = 2166136261u;
        for (int i = 0; i < n; i++) hash = (hash ^ (uint32_t)vector[i])*16777619u;
        printf("%d %d %u\n", split, stereo, hash);
    }
    return 0;
}
