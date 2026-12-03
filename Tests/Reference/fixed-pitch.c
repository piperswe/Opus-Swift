/* Reference pitch whitening, coarse and refined search, and octave removal. */
#include "config.h"
#include "celt/pitch.h"
#include <stdint.h>
#include <stdio.h>

int main(void) {
    uint32_t seed = 42;
    for (int frame = 0; frame < 384; frame++) {
        const int lengths[] = {120, 240, 480, 960, 256, 192};
        int n = lengths[frame%6], length = 1024+n, channels = 1+frame/6%2;
        celt_sig signal[2][1984], *input[] = {signal[0], signal[1]};
        for (int ch = 0; ch < channels; ch++) for (int i = 0; i < length; i++) {
            seed = 1664525u*seed+1013904223u;
            int noise = ((int)(seed >> 16)-32768) >> (frame/2%9);
            int wave = (i % (17+frame%240))*29-2000;
            if (frame%7 < 3) noise >>= 8;
            signal[ch][i] = (frame%13 == 0 ? 0 : noise+wave)*4096;
        }
        opus_val16 down[992];
        pitch_downsample(input, down, length, channels, 0);
        int pitch;
        pitch_search(down+512, down, n, 1024-45, &pitch, 0);
        pitch = 1024-pitch;
        int refined = pitch;
        int gain = remove_doubling(down, 1024, 15, n, &refined, 15+frame*31%980, (frame%8)*3072, 0);
        uint32_t hash = 2166136261u;
        for (int i = 0; i < length/2; i++) hash = (hash ^ (uint16_t)down[i])*16777619u;
        printf("%u %d %d %d\n", hash, pitch, refined, gain);
    }
    return 0;
}
