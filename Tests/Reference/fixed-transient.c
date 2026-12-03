/* Reference values for CELT transient decisions and the Q14 VBR estimate. */
#include "celt/celt_encoder.c"
#include <stdint.h>
#include <stdio.h>

int main(void) {
    uint32_t seed = 42;
    opus_val32 input[2160];
    for (int lm = 0; lm < 4; lm++) {
        int len = 120 + (120 << lm);
        for (int frame = 0; frame < 96; frame++) {
            int channels = 1 + frame % 2;
            for (int ch = 0; ch < channels; ch++) {
                int onset = len * (1 + (frame + ch * 3) % 7) / 8;
                for (int i = 0; i < len; i++) {
                    seed = 1664525u * seed + 1013904223u;
                    int x = (int)(seed >> 16) - 32768;
                    if (frame % 12 == 0) x = 0;
                    else if (frame % 12 == 1) x = i == onset ? 32767 : 0;
                    else if (i < onset) x >>= (frame / 2) % 14;
                    input[ch * len + i] = x * 4096 + (i % 8) * 512;
                }
            }
            for (int weak = 0; weak <= 1; weak++) {
                opus_val16 estimate;
                int channel = 0, weak_transient;
                int transient = transient_analysis(input, len, channels, &estimate,
                        &channel, weak, &weak_transient);
                printf("%d %d %d %d\n", transient, estimate, channel, weak_transient);
            }
        }
    }
    return 0;
}
