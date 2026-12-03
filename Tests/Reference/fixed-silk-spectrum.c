/* Burg recursion, spectral interpolation and subframe gain limiting from libopus. */
#include "config.h"
#include "fixed/main_FIX.h"
#include <stdint.h>
#include <stdio.h>

static uint32_t mix(uint32_t hash, int value) { return (hash^(uint32_t)value)*16777619u; }

int main(void) {
    for (int rate=8; rate<=16; rate+=4) for (int blocks=2; blocks<=4; blocks+=2) {
        int order=rate==16 ? 16 : 10, length=5*rate+order;
        uint32_t seed=42;
        silk_encoder_state_FIX state={0};
        state.sCmn.nb_subfr=blocks;
        state.sCmn.subfr_length=5*rate;
        state.sCmn.predictLPCOrder=order;
        state.sCmn.useInterpolatedNLSFs=1;
        for (int frame=0; frame<96; frame++) {
            opus_int16 x[384], nlsf[16];
            opus_int32 a[16], energy, local[4];
            silk_encoder_control_FIX ctrl={0};
            int period=17+frame%41;
            for (int i=0; i<blocks*length; i++) {
                seed=1664525u*seed+1013904223u;
                int sample=(int16_t)(seed>>16);
                if (frame%3==1) sample=(i%period)*32000/period-16000+sample/32;
                if (frame%12==0) sample=0;
                x[i]=sample>>(2+frame%11);
            }
            int min_gain=107374+(frame%7)*1500000, q;
            silk_burg_modified_c(&energy,&q,a,x,min_gain,length,blocks,order,0);
            uint32_t ah=2166136261u, nh=2166136261u, gh=2166136261u;
            for (int j=0; j<order; j++) ah=mix(ah,a[j]);
            state.sCmn.first_frame_after_reset=frame%16==0;
            silk_find_LPC_FIX(&state.sCmn,nlsf,x,min_gain);
            for (int j=0; j<order; j++) {
                nh=mix(nh,nlsf[j]);
                state.sCmn.prev_NLSFq_Q15[j]=nlsf[j];
            }
            silk_NLSF2A(ctrl.PredCoef_Q12[0],nlsf,order,0);
            for (int j=0; j<order; j++) ctrl.PredCoef_Q12[1][j]=ctrl.PredCoef_Q12[0][j]/2;
            for (int k=0; k<blocks; k++) {
                local[k]=4+(frame+k*3)%35;
                ctrl.Gains_Q16[k]=32768+(frame+1)*(k+1)*19931;
            }
            state.sCmn.SNR_dB_Q7=128*(5+frame%35);
            state.sCmn.indices.signalType=(frame%2) ? TYPE_VOICED : TYPE_UNVOICED;
            state.sCmn.nStatesDelayedDecision=2;
            ctrl.LTPredCodGain_Q7=frame*37;
            silk_residual_energy_FIX(ctrl.ResNrg,ctrl.ResNrgQ,x,ctrl.PredCoef_Q12,local,5*rate,blocks,order,0);
            silk_process_gains_FIX(&state,&ctrl,CODE_INDEPENDENTLY);
            for (int k=0; k<blocks; k++) gh=mix(gh,ctrl.GainsUnq_Q16[k]);
            printf("%d %d %d %08x %d %d %08x %d %08x\n",rate,blocks,frame,ah,energy,q,nh,state.sCmn.indices.NLSFInterpCoef_Q2,gh);
        }
    }
}
