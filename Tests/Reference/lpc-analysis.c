/* Fingerprint the scalar speech predictor on noise, periodic PCM, and silence. */
#include "main_FLP.h"
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static uint32_t mix(uint32_t hash, uint32_t value) {
    return (hash ^ value)*16777619u;
}

static uint32_t bits(float value) {
    uint32_t result;
    memcpy(&result, &value, sizeof(result));
    return result;
}

int main(void) {
    for (int rate = 8; rate <= 16; rate += 4) {
        int order = rate == 16 ? 16 : 10;
        for (int blocks = 2; blocks <= 4; blocks += 2) {
            uint32_t seed = 42, hash = 2166136261u;
            int length = order + 5*rate;
            for (int frame = 0; frame < 128; frame++) {
                float input[384], coefficients[16];
                for (int i = 0; i < length*blocks; i++) {
                    seed = 1664525u*seed + 1013904223u;
                    int noise = (int16_t)(seed >> 16);
                    input[i] = frame%5 == 0 ? 0 : frame%5 == 1 ? (i%7-3)*4096 : noise;
                }
                float residual = silk_burg_modified_FLP(coefficients, input, frame%2 ? 0.01f : 0.0001f, length, blocks, order, 0);
                opus_int16 nlsf[16];
                silk_A2NLSF_FLP(nlsf, coefficients, order);
                hash = mix(hash, bits(residual));
                for (int j = 0; j < order; j++) {
                    hash = mix(hash, bits(coefficients[j]));
                    hash = mix(hash, nlsf[j]);
                }
                opus_int8 path[17];
                opus_int16 weights[16];
                silk_NLSF_VQ_weights_laroia(weights, nlsf, order);
                int cost = silk_NLSF_encode(path, nlsf, order == 16 ? &silk_NLSF_CB_WB : &silk_NLSF_CB_NB_MB,
                    weights, 2100 + 5*frame, 1 + frame%16, frame%3);
                hash = mix(hash, cost);
                for (int j = 0; j <= order; j++) hash = mix(hash, (uint32_t)path[j]);
                for (int j = 0; j < order; j++) hash = mix(hash, nlsf[j]);
            }
            printf("%d %d %08x\n", rate, blocks, hash);
        }
    }
    return 0;
}
