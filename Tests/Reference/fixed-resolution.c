/* Time-frequency resolution selection on normalized fixed-point CELT spectra. */
#include "celt/celt_encoder.c"
#include <stdint.h>
#include <stdio.h>

int main(void) {
    const CELTMode *mode = opus_custom_mode_create(48000, 960, NULL);
    uint32_t seed = 42;
    for (int lm = 0; lm < 4; lm++) {
        for (int frame = 0; frame < 128; frame++) {
            int end = 13 + frame % 9, capacity = 30 + frame * 13 % 280;
            int bins = 120 << lm, importance[21], resolution[21];
            celt_norm spectrum[960];
            for (int band = 0; band < end; band++) {
                seed = seed * 1664525u + 1013904223u;
                importance[band] = 13 + seed % 196;
            }
            for (int i = 0; i < bins; i++) {
                seed = seed * 1664525u + 1013904223u;
                int amplitude = (int)(seed >> 17) - 16384;
                if (frame % 3 == 0) amplitude = i % 4 == 0 ? amplitude : 0;
                if (frame % 3 == 1) amplitude = (i % 7 - 3) * 512 + (amplitude >> 6);
                spectrum[i] = amplitude >> 2;
            }
            int estimate = frame * 157 % 16385;
            int select = tf_analysis(mode, end, frame % 2, resolution, IMAX(80, 20480/capacity+2),
                                     spectrum, bins, lm, estimate, 0, importance);
            printf("%d ", select);
            for (int i = 0; i < end; i++) printf("%d", resolution[i]);
            puts("");
        }
    }
    return 0;
}
