/* First-frame mode, channel and bandwidth decisions without tonality lookahead. */
#include <stdio.h>
#include <stdint.h>
#include "opus.h"

int main(void) {
    const int rates[] = {8000, 12000, 16000, 24000, 48000};
    const int bitrates[] = {6000, 9000, 12000, 16000, 18000, 20000, 24000, 32000, 48000, 64000, 96000};
    const int applications[] = {OPUS_APPLICATION_VOIP, OPUS_APPLICATION_AUDIO, OPUS_APPLICATION_RESTRICTED_LOWDELAY};
    int16_t pcm[1920];
    uint32_t seed = 42;
    for (int i = 0; i < 1920; i++) {
        seed = seed*1664525u + 1013904223u;
        pcm[i] = (int16_t)(seed >> 16);
    }
    for (int r = 0; r < 5; r++) for (int c = 1; c <= 2; c++) {
        for (int app = 0; app < 3; app++) for (int signal = OPUS_SIGNAL_VOICE; signal <= OPUS_SIGNAL_MUSIC; signal++) {
            printf("%d %d %d %d", rates[r], c, applications[app], signal);
            for (int b = 0; b < 11; b++) {
                int error;
                unsigned char data[1276];
                OpusEncoder *enc = opus_encoder_create(rates[r], c, applications[app], &error);
                if (!enc || error || opus_encoder_ctl(enc, OPUS_SET_COMPLEXITY(5)) ||
                    opus_encoder_ctl(enc, OPUS_SET_BITRATE(bitrates[b])) ||
                    opus_encoder_ctl(enc, OPUS_SET_VBR(0)) || opus_encoder_ctl(enc, OPUS_SET_SIGNAL(signal))) return 1;
                int n = opus_encode(enc, pcm, rates[r]/50, data, sizeof(data));
                if (n <= 0) return 1;
                printf(" %02x", data[0] & 0xfc);
                opus_encoder_destroy(enc);
            }
            putchar('\n');
        }
    }
    return 0;
}
