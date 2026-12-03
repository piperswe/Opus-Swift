/* Compare pitch whitening and the unvoiced offset against the scalar SILK functions. */
#include "main_FLP.h"
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static uint32_t add_float(uint32_t hash, float value) {
    uint32_t bits;
    memcpy(&bits,&value,sizeof(bits));
    return (hash^bits)*16777619u;
}

int main(void) {
    const int orders[] = {6,8,6,8,10,10,12,12,16,16,16};
    for (int rate=8; rate<=16; rate+=4) for (int ms=10; ms<=20; ms+=10) {
        uint32_t seed=42, hash=2166136261u;
        for (int frame=0; frame<88; frame++) {
            silk_encoder_state_FLP s={0};
            silk_encoder_control_FLP c={0};
            int order=orders[frame%11];
            s.sCmn.fs_kHz=rate;
            s.sCmn.nb_subfr=ms/5;
            s.sCmn.subfr_length=5*rate;
            s.sCmn.frame_length=ms*rate;
            s.sCmn.ltp_mem_length=20*rate;
            s.sCmn.la_pitch=2*rate;
            s.sCmn.pitch_LPC_win_length=(ms+4)*rate;
            s.sCmn.pitchEstimationLPCOrder=rate!=16 && order>10 ? 10 : order;
            s.sCmn.first_frame_after_reset=1;
            s.sCmn.la_shape=5*rate;
            s.sCmn.shapeWinLength=15*rate;
            s.sCmn.shapingLPCOrder=12;
            float x[720],residual[720];
            for (int i=0; i<(25+ms)*rate; i++) {
                seed=1664525u*seed+1013904223u;
                float sample=(int16_t)(seed>>16);
                if(frame%4==0) sample=0;
                if(frame%4==1) sample=(i%73-36)*480;
                if(frame%4==2 && (i/(2*rate))%2) sample*=0.03125f;
                x[i]=sample;
            }
            silk_find_pitch_lags_FLP(&s,&c,residual,x+20*rate,0);
            silk_noise_shape_analysis_FLP(&s,&c,residual+20*rate,x+20*rate);
            hash=add_float(hash,c.predGain);
            for (int i=0; i<(22+ms)*rate; i++) hash=add_float(hash,residual[i]);
            hash=(hash^s.sCmn.indices.quantOffsetType)*16777619u;
        }
        printf("%d %d %08x\n",rate,ms,hash);
    }
}
