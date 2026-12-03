/* Exercise voiced pulse trellises, live history, changing gain, and rewhitening. */
#include "main_FLP.h"
#include <stdint.h>
#include <stdio.h>
int main(void) {
    for (int rate=8; rate<=16; rate+=4) for (int blocks=2; blocks<=4; blocks+=2) {
        silk_nsq_state state={0}; state.prev_gain_Q16=65536; state.lagPrev=100;
        uint32_t seed=42;
        for (int frame=0; frame<48; frame++) {
            silk_encoder_state_FLP s={0}; silk_encoder_control_FLP c={0}; float x[320]; opus_int8 pulses[320];
            int length=5*rate, lanes=1+frame%4, voiced=frame%7!=0, order=rate==16?16:10;
            s.sCmn.fs_kHz=rate; s.sCmn.nb_subfr=blocks; s.sCmn.frame_length=length*blocks;
            s.sCmn.subfr_length=length; s.sCmn.predictLPCOrder=order; s.sCmn.shapingLPCOrder=12;
            s.sCmn.ltp_mem_length=rate*20; s.sCmn.nStatesDelayedDecision=lanes; s.sCmn.warping_Q16=lanes==1?0:rate*983;
            s.sCmn.indices.signalType=voiced?2:1; s.sCmn.indices.Seed=frame%4; s.sCmn.indices.quantOffsetType=frame%2;
            s.sCmn.indices.LTP_scaleIndex=frame%3; s.sCmn.indices.NLSFInterpCoef_Q2=(blocks==4 && frame%2)?2:4;
            c.Lambda=1.f+0.8f*silk_Quantization_Offsets_Q10[voiced][frame%2]/1024.f;
            for (int k=0; k<blocks; k++) {
                c.Tilt[k]=-0.25f; c.LF_AR_shp[k]=0.625f; c.LF_MA_shp[k]=-0.75f; c.HarmShapeGain[k]=0.25f;
                c.Gains[k]=176.f+((frame+k)%7)*31.f; c.pitchL[k]=voiced? rate*(2+(frame/2)%15)+k:0;
                c.LTPCoef[k*5+1]=0.125f; c.LTPCoef[k*5+2]=0.625f; c.LTPCoef[k*5+3]=0.125f;
                c.AR[k*MAX_SHAPE_LPC_ORDER]=0.125f; c.AR[k*MAX_SHAPE_LPC_ORDER+1]=-0.0625f;
            }
            c.PredCoef[0][0]=s.sCmn.indices.NLSFInterpCoef_Q2==4?0.5f:0.375f; c.PredCoef[1][0]=0.5f;
            c.PredCoef[0][1]=c.PredCoef[1][1]=-0.125f;
            for (int i=0; i<length*blocks; i++) { seed=1664525u*seed+1013904223u; x[i]=(int16_t)(seed>>16)/4; }
            silk_NSQ_wrapper_FLP(&s,&c,&s.sCmn.indices,&state,pulses,x);
            uint32_t hash=2166136261u,pcm=hash,shape=hash;
            for (int i=0; i<length*blocks; i++) hash=(hash^(uint32_t)pulses[i])*16777619u;
            for (int i=0; i<rate*20; i++) {
                pcm=(pcm^(uint32_t)state.xq[i])*16777619u;
                shape=(shape^(uint32_t)state.sLTP_shp_Q14[i])*16777619u;
            }
            printf("%d %d %d %d %08x %08x %08x\n",rate,blocks,frame,s.sCmn.indices.Seed,hash,pcm,shape);
        }
    }
    return 0;
}
