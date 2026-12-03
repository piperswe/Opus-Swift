/* Fixed spectral tilt, inter-channel correlation and spreading decisions. */
#include "celt/celt_encoder.c"
#include <stdio.h>
#include <stdint.h>

int main(void) {
    const CELTMode *mode = opus_custom_mode_create(48000, 960, NULL);
    uint32_t seed = 42;
    opus_val16 saving = 0;
    int spread = SPREAD_NORMAL, average = 256, hf = 0, tap = 0;
    for (int frame = 0; frame < 512; frame++) {
        int lm = frame % 4, channels = 1+frame/4%2, n = 120 << lm, end = 13+frame%9;
        int intensity = (frame*7)%(end+1), rate = 32000+(frame*313)%96000;
        celt_norm spectrum[1920];
        opus_val16 energy[42];
        int weight[21];
        for (int i = 0; i < 21; i++) {
            seed = seed*1664525u+1013904223u;
            weight[i] = 1 << (seed%6);
        }
        for (int i = 0; i < 42; i++) {
            seed = seed*1664525u+1013904223u;
            energy[i] = (int)(seed%25000)-17000;
        }
        for (int ch = 0; ch < channels; ch++) for (int i = 0; i < n; i++) {
            seed = seed*1664525u+1013904223u;
            int x = ((int)(seed >> 17)-16384) >> (frame/8%6);
            if (ch && frame%3 == 1) x = spectrum[i];
            if (ch && frame%3 == 2) x = -spectrum[i];
            spectrum[ch*n+i] = x;
        }
        AnalysisInfo analysis = {0};
        analysis.valid = frame%3 != 0;
        analysis.tonality_slope = (frame%128-64)/128.f;
        int dual = lm && channels == 2 ? stereo_analysis(mode, spectrum, lm, n) : 0;
        int trim = alloc_trim_analysis(mode, spectrum, energy, end, lm, channels, n, &analysis, &saving,
            frame*157%16385, intensity, frame*67%2049-1024, rate, 0);
        spread = spreading_decision(mode, spectrum, &average, spread, &hf, &tap, frame%3 == 1,
                                   end, channels, 1 << lm, weight);
        printf("%d %d %d %d %d %d %d\n", dual, trim, saving, spread, average, hf, tap);
    }
    return 0;
}
