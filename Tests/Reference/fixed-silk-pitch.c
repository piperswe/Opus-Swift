/* Pitch whitening and noise-shaping offset from the pinned fixed-point encoder. */
#include "config.h"
#include "fixed/main_FIX.h"
#include <stdint.h>
#include <stdio.h>

int main(void) {
    const int orders[] = {6,8,6,8,10,10,12,12,16,16,16};
    const int shaping[] = {12,14,12,14,16,16,20,20,24,24,24};
    for (int rate=8; rate<=16; rate+=4) for (int ms=10; ms<=20; ms+=10) {
        uint32_t seed=42;
        for (int frame=0; frame<88; frame++) {
            int level=frame%11;
            silk_encoder_state_FIX s={0};
            silk_encoder_control_FIX c={0};
            s.sCmn.fs_kHz=rate;
            s.sCmn.nb_subfr=ms/5;
            s.sCmn.subfr_length=5*rate;
            s.sCmn.frame_length=ms*rate;
            s.sCmn.ltp_mem_length=20*rate;
            s.sCmn.la_pitch=2*rate;
            s.sCmn.pitch_LPC_win_length=(ms+4)*rate;
            s.sCmn.pitchEstimationLPCOrder=rate!=16 && orders[level]>10 ? 10 : orders[level];
            s.sCmn.first_frame_after_reset=1;
            s.sCmn.la_shape=(level==0 || level==2 ? 3 : 5)*rate;
            s.sCmn.shapeWinLength=5*rate+2*s.sCmn.la_shape;
            s.sCmn.shapingLPCOrder=shaping[level];
            s.sCmn.warping_Q16=level>=4 ? rate*983 : 0;
            silk_control_SNR(&s.sCmn,3200+1000*frame);
            opus_int16 x[720], residual[672];
            for (int i=0; i<(25+ms)*rate; i++) {
                seed=1664525u*seed+1013904223u;
                int sample=(int16_t)(seed>>16);
                if (frame%4==0) sample=0;
                if (frame%4==1) sample=(i%73-36)*480;
                if (frame%4==2 && (i/(2*rate))%2) sample >>= 5;
                x[i]=sample;
            }
            silk_find_pitch_lags_FIX(&s,&c,residual,x,0);
            silk_noise_shape_analysis_FIX(&s,&c,residual+20*rate,x+20*rate,0);
            uint32_t hash=2166136261u;
            for (int i=0; i<(22+ms)*rate; i++) hash=(hash^(uint32_t)residual[i])*16777619u;
            printf("%d %d %d %d %08x %d\n",rate,ms,frame,c.predGain_Q16,hash,s.sCmn.indices.quantOffsetType);
        }
    }
}
