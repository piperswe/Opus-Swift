/* VAD outputs for alternating silence, full-scale and low-level seeded noise. */
#include <stdio.h>
#include <stdint.h>
#include "main.h"

int main(void) {
    for (int rate = 8; rate <= 16; rate += 4) {
        for (int duration = 10; duration <= 20; duration += 10) {
            silk_encoder_state state = {0};
            state.fs_kHz = rate;
            state.frame_length = rate*duration;
            silk_VAD_Init(&state.sVAD);
            uint32_t seed = 42, hash = 2166136261u;
            for (int f = 0; f < 1200; f++) {
                int16_t pcm[320];
                for (int i = 0; i < state.frame_length; i++) {
                    seed = seed*1664525u + 1013904223u;
                    pcm[i] = f%19 < 4 ? 0 : ((int16_t)(seed >> 16)) >> (f%16);
                }
                silk_VAD_GetSA_Q8_c(&state, pcm);
                hash = (hash ^ (uint32_t)state.speech_activity_Q8)*16777619u;
                hash = (hash ^ (uint32_t)state.input_tilt_Q15)*16777619u;
                for (int b = 0; b < 4; b++) hash = (hash ^ (uint32_t)state.input_quality_bands_Q15[b])*16777619u;
            }
            printf("%d %d %08x\n", rate, duration, hash);
        }
    }
    return 0;
}
