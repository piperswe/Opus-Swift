/* Music probability, switching bounds and bandwidth of the scalar analysis. */
#include "analysis.h"
#include <stdint.h>
#include <stdio.h>

int main(void) {
    const int rates[] = {16000, 24000, 48000};
    const int units[] = {8,8,4,2,1,1,8,4,2,2};
    int error;
    const CELTMode *mode = opus_custom_mode_create(48000, 960, &error);
    if (!mode || error) return 1;
    for (int r = 0; r < 3; r++) for (int ch = 1; ch <= 2; ch++) {
        TonalityAnalysisState analysis;
        uint32_t seed = 42;
        int offset = 0;
        tonality_analysis_init(&analysis, rates[r]);
        for (int frame = 0; frame < 100; frame++) {
            int n = rates[r]/400 * units[frame%10];
            int16_t pcm[1920];
            for (int i = 0; i < n*ch; i++) {
                seed = seed*1664525u + 1013904223u;
                int saw = ((offset+i/ch)%149-74)*270;
                int noise = (int16_t)(seed >> 16);
                pcm[i] = frame%31 < 5 ? 0 : frame%31 < 13 ? noise : saw+(noise >> 3);
            }
            offset += n;
            AnalysisInfo out = {0};
            run_analysis(&analysis, mode, pcm, n, n, 0, -2, ch, rates[r], 16, downmix_int, &out);
            printf("%d %d %d %d %.8g %.8g %.8g %.8g %.8g %.8g %.8g", rates[r], ch, n, out.valid ? out.bandwidth : -1,
                out.music_prob, out.music_prob_min, out.music_prob_max, out.tonality, out.tonality_slope, out.activity, out.max_pitch_ratio);
            for (int i = 0; i < 19; ++i) printf(" %u", (unsigned)out.leak_boost[i]);
            putchar('\n');
        }
    }
    return 0;
}
