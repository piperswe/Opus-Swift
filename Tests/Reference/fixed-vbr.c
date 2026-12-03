/* Reference targets and rate-control state in eighth bits per CELT frame. */
#include "celt/celt_encoder.c"
#include <stdio.h>

int main(void) {
    const CELTMode *mode = opus_custom_mode_create(48000, 960, NULL);
    int drift = 0, reservoir = 0, count = 0;
    for (int frame = 0; frame < 1536; frame++) {
        int lm = frame % 4, channels = 1 + frame / 4 % 2;
        int rate = 500 + frame * 751 % 43000, equivalent = 12000 + frame * 311 % 128000;
        int constrained = frame / 8 % 2, lfe = frame % 17 == 0, surround = frame % 5 == 0;
        int transient = frame * 157 % 16385, temporal = frame * 193 % 4609 - 1536;
        AnalysisInfo analysis = {0};
        analysis.valid = frame % 3 != 0;
        analysis.tonality = (frame % 128) / 128.f;
        analysis.activity = (frame % 32) / 32.f;
        int base = rate - (40 * channels + 20) * 8 + (constrained ? ((-drift) >> (3-lm)) : 0);
        int target = compute_vbr(mode, &analysis, base, lm, equivalent, frame % 22, channels,
            frame * 7 % 22, constrained, frame * 47 % 385, frame * 23 % 1000,
            transient, frame % 7 == 0, frame * 41 % 30720 - 5120, lfe,
            surround, frame * 33 % 2049 - 1024, temporal);
        int maximum = 1275 >> (3-lm), minimum = 2 + frame % 19;
        int bytes = IMIN(maximum, IMAX(minimum, (target+32) >> 6));
        int delta = target-rate, silent = frame % 41 == 0;
        if (silent) { bytes = 2; delta = 0; }
        int alpha = count < 970 ? celt_rcp((++count+20) << 16) : QCONST16(.001f,15);
        if (constrained) {
            reservoir += bytes*64-rate;
            drift += MULT16_32_Q15(alpha, delta*(1 << (3-lm)));
            if (reservoir < 0) {
                if (!silent) bytes += -reservoir/64;
                reservoir = 0;
            }
        }
        printf("%d %d %d %d\n", target, IMIN(maximum,bytes), drift, reservoir);
    }
    return 0;
}
