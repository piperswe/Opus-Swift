/* Repeated SILK mid/side analysis, including tapering and forced mono. */
#include "main.h"
#include <stdint.h>
#include <stdio.h>

static uint32_t mix(uint32_t h, int x) { return (h^(uint32_t)x)*16777619u; }

int main(void) {
    for (int rate = 8; rate <= 16; rate += 4) for (int ms = 10; ms <= 20; ms += 10) {
        stereo_enc_state state = {0};
        state.mid_side_amp_Q0[1] = state.mid_side_amp_Q0[3] = 1;
        state.smth_width_Q14 = 16384;
        uint32_t seed = 42, hash = 2166136261u;
        int n = ms*rate;
        for (int f = 0; f < 100; f++) {
            int16_t left[322] = {0}, right[322] = {0};
            for (int i = 0; i < n; i++) {
                seed = seed*1664525u+1013904223u;
                left[i+2] = (int16_t)(seed >> 16);
                seed = seed*1664525u+1013904223u;
                right[i+2] = f%4 == 0 ? left[i+2] : f%4 == 1 ? 0 : (int16_t)(seed >> 16);
            }
            int8_t indices[2][3], mid_only;
            int32_t rates[2];
            silk_stereo_LR_to_MS(&state, left+2, right+2, indices, &mid_only, rates,
                8000+f%12*4500, f*37%256, f%17==0, rate, n);
            for (int i = 1; i <= n; i++) { hash = mix(hash,left[i]); hash = mix(hash,right[i]); }
            hash = mix(hash,5*indices[0][2]+indices[1][2]);
            for (int b = 0; b < 2; b++) {
                hash = mix(hash,indices[b][0]); hash = mix(hash,indices[b][1]); hash = mix(hash,rates[b]);
            }
            hash = mix(hash,mid_only);
        }
        printf("%d %d %08x\n",rate,ms,hash);
    }
    return 0;
}
