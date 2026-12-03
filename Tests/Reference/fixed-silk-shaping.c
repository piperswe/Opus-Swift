/* Fixed SILK gains, noise-shaping coefficients, smoothing state and quantizer cost. */
#include "config.h"
#include "fixed/main_FIX.h"
#include <stdint.h>
#include <stdio.h>

static uint32_t mix(uint32_t h, int x) { return (h^(uint32_t)x)*16777619u; }

int main(void) {
    const int orders[]={12,14,12,14,16,16,20,20,24,24,24}, states[]={1,1,2,2,2,2,3,3,4,4,4};
    for (int rate=8; rate<=16; rate+=4) for (int ms=10; ms<=20; ms+=10) {
        uint32_t seed=42;
        silk_encoder_state_FIX s={0};
        for (int frame=0; frame<110; frame++) {
            silk_encoder_control_FIX c={0};
            int level=frame%11, blocks=ms/5, voiced=frame%3==1;
            s.sCmn.fs_kHz=rate;
            s.sCmn.nb_subfr=blocks;
            s.sCmn.subfr_length=5*rate;
            s.sCmn.frame_length=ms*rate;
            s.sCmn.la_shape=(level==0 || level==2 ? 3 : 5)*rate;
            s.sCmn.shapeWinLength=5*rate+2*s.sCmn.la_shape;
            s.sCmn.shapingLPCOrder=orders[level];
            s.sCmn.nStatesDelayedDecision=states[level];
            s.sCmn.warping_Q16=level>=4 ? rate*983 : 0;
            s.sCmn.useCBR=frame%2;
            s.sCmn.speech_activity_Q8=(151*frame)%256;
            s.sCmn.input_quality_bands_Q15[0]=(1971*frame)%32768;
            s.sCmn.input_quality_bands_Q15[1]=(9023*frame)%32768;
            s.sCmn.indices.signalType=voiced ? TYPE_VOICED : TYPE_UNVOICED;
            s.LTPCorr_Q15=voiced ? frame*239%32768 : 0;
            for (int k=0;k<blocks;k++) c.pitchL[k]=rate*(4+(frame+k)%12);
            c.predGain_Q16=65536+frame*15238;
            silk_control_SNR(&s.sCmn,3200+1000*frame);
            opus_int16 x[720];
            for (int i=0;i<(25+ms)*rate;i++) {
                seed=1664525u*seed+1013904223u;
                int sample=(int16_t)(seed>>16);
                if (frame%4==0) sample=0;
                if (frame%4==1) sample=(i%73-36)*480;
                if (frame%4==2 && (i/(2*rate))%2) sample >>= 5;
                x[i]=sample;
            }
            silk_noise_shape_analysis_FIX(&s,&c,x+20*rate,x+20*rate,0);
            uint32_t gain=2166136261u, ar=gain, lf=gain, smooth=gain;
            for (int k=0;k<blocks;k++) {
                gain=mix(gain,c.Gains_Q16[k]);
                lf=mix(lf,c.LF_shp_Q14[k]);
                for (int j=0;j<orders[level];j++) ar=mix(ar,c.AR_Q13[k*MAX_SHAPE_LPC_ORDER+j]);
            }
            for (int k=0;k<4;k++) {
                smooth=mix(smooth,c.Tilt_Q14[k]);
                smooth=mix(smooth,c.HarmShapeGain_Q14[k]);
            }
            silk_process_gains_FIX(&s,&c,CODE_INDEPENDENTLY);
            printf("%d %d %d %d %08x %08x %08x %08x %d %d %d %d\n",rate,ms,frame,c.coding_quality_Q14,gain,ar,lf,smooth,
                   s.sShape.Tilt_smth_Q16,s.sShape.HarmShapeGain_smth_Q16,s.sCmn.indices.quantOffsetType,c.Lambda_Q10);
        }
    }
}
