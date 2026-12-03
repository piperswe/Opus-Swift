/* Replay dynamic encoder allocation using Q10 band energies and tonality data. */
#include "celt/celt_encoder.c"
#include <stdint.h>
#include <stdio.h>

static uint32_t seed = 42;
static uint32_t draw(void) {
    seed = seed * 1664525u + 1013904223u;
    return seed;
}

int main(void) {
    const CELTMode *mode = opus_custom_mode_create(48000, 960, NULL);
    for (int lm = 0; lm < 4; lm++) for (int frame = 0; frame < 128; frame++) {
        int channels = 1 + frame % 2, end = 17 + frame % 5, start = frame % 7 == 0 ? 14 : 0;
        int capacity = 15 + frame * 23 % 220, depth = 8 + frame % 17;
        opus_val16 band[42], longer[42], previous[42], surround[21];
        AnalysisInfo analysis = {0};
        analysis.valid = frame % 3 != 0;
        for (int i = 0; i < 42; i++) {
            band[i] = (int)(draw() % 25000) - 17000;
            longer[i] = (int)(draw() % 25000) - 17000;
            previous[i] = (int)(draw() % 25000) - 17000;
        }
        for (int i = 0; i < 21; i++) {
            surround[i] = frame % 4 == 0 ? draw() % 3000 : 0;
            if (i < LEAK_BANDS) analysis.leak_boost[i] = draw() % 128;
        }
        int offsets[21], importance[21] = {0}, spread[21];
        opus_int32 boost;
        int max_depth = dynalloc_analysis(band, longer, previous, 21, start, end, channels, offsets, depth,
            mode->logN, (frame / 2) % 2, (frame / 4) % 2, (frame / 8) % 2, mode->eBands, lm, capacity,
            &boost, frame % 13 == 0, surround, &analysis, importance, spread);
        uint32_t hash = 2166136261u;
        for (int i = start; i < end; i++) {
            hash = (hash ^ offsets[i]) * 16777619u;
            hash = (hash ^ importance[i]) * 16777619u;
        }
        for (int i = 0; i < end; i++) hash = (hash ^ spread[i]) * 16777619u;
        printf("%d %d %u\n", max_depth, (int)boost, hash);
    }
    return 0;
}
