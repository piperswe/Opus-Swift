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
            uint32_t seed = 42, hash = 2166136261u, interp_hash = 2166136261u;
            silk_encoder_state state = {0};
            state.subfr_length = 5*rate;
            state.nb_subfr = blocks;
            state.predictLPCOrder = order;
            state.psNLSF_CB = order == 16 ? &silk_NLSF_CB_WB : &silk_NLSF_CB_NB_MB;
            state.useInterpolatedNLSFs = 1;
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
                state.first_frame_after_reset = frame%17 == 0;
                state.NLSF_MSVQ_Survivors = 1+frame%16;
                state.indices.signalType = frame%3;
                state.speech_activity_Q8 = (197*frame)%256;
                silk_find_LPC_FLP(&state,nlsf,input,frame%2 ? 0.01f : 0.0001f,0);
                interp_hash = mix(interp_hash,state.indices.NLSFInterpCoef_Q2);
                for(int j=0; j<order; j++) interp_hash=mix(interp_hash,nlsf[j]);
                opus_int16 lpc[2][16];
                silk_process_NLSFs(&state,lpc,nlsf,state.prev_NLSFq_Q15);
                for(int j=0; j<=order; j++) interp_hash=mix(interp_hash,(uint32_t)state.indices.NLSFIndices[j]);
                for(int j=0; j<order; j++) {
                    interp_hash=mix(interp_hash,(uint32_t)lpc[0][j]);
                    interp_hash=mix(interp_hash,(uint32_t)lpc[1][j]);
                }
                memcpy(state.prev_NLSFq_Q15,nlsf,order*sizeof(*nlsf));
            }
            printf("%d %d %08x %08x\n", rate, blocks, hash, interp_hash);
        }
    }
    return 0;
}
