/* Individual intra and inter trials of the scalar fixed-point quantizer. */
#include "celt/quant_bands.c"
#include <stdint.h>
#include <stdio.h>

int main(void) {
    const CELTMode *mode = opus_custom_mode_create(48000,960,NULL);
    uint32_t seed = 42;
    for (int lm=0; lm<4; lm++) for (int frame=0; frame<64; frame++) {
        const int channels = 1+frame%2, start = frame%5 == 0 ? 17 : 0;
        const int intra = (frame/2)%2, lfe = frame%7 == 0;
        const int capacity = 1+(frame*17)%90, budget = capacity*8;
        const int max_decay = lfe ? 3072 : start == 0 ? IMIN(16384,capacity*128) : 16384;
        opus_val16 target[42], old[42], error[42];
        unsigned char bytes[100] = {0};
        ec_enc coder;
        ec_enc_init(&coder,bytes,capacity);
        for (int j=0; j<42; j++) {
            seed = seed*1664525u+1013904223u;
            target[j] = (int)(seed%30500)-20500;
            seed = seed*1664525u+1013904223u;
            old[j] = (int)(seed%30500)-22000;
            error[j] = target[j];
        }
        int penalty=quant_coarse_energy_impl(mode,start,21,target,old,budget,ec_tell(&coder),
                e_prob_model[lm][intra],error,&coder,channels,lm,intra,max_decay,lfe);
        uint32_t hash=2166136261u;
        for (int i=0; i<42; i++) {
            hash=(hash^(uint16_t)old[i])*16777619u;
            hash=(hash^(uint16_t)error[i])*16777619u;
        }
        unsigned range=coder.rng, tell=ec_tell_frac(&coder);
        ec_enc_done(&coder);
        for (int j=0; j<capacity; j++) hash=(hash^bytes[j])*16777619u;
        printf("%d %u %u %u\n",penalty,range,tell,hash);
    }
    return 0;
}
