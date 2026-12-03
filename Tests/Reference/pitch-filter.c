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
    const int decisions[] = {1,1,2,2,2,2,3,3,4,4,4};
    const int shaping_orders[] = {12,14,12,14,16,16,20,20,24,24,24};
    const int orders[] = {6,8,6,8,10,10,12,12,16,16,16};
    for (int rate=8; rate<=16; rate+=4) for (int ms=10; ms<=20; ms+=10) {
        uint32_t seed=42, hash=2166136261u, gain_hash=2166136261u, quant_hash=2166136261u, pulse_hash=2166136261u, shape_hash=2166136261u;
        silk_nsq_state quantizer={0};
        quantizer.prev_gain_Q16=65536;
        quantizer.lagPrev=100;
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
            int complexity=frame%11;
            s.sCmn.la_shape=(complexity==0 || complexity==2 ? 3 : 5)*rate;
            s.sCmn.shapeWinLength=5*rate+2*s.sCmn.la_shape;
            s.sCmn.shapingLPCOrder=shaping_orders[complexity];
            s.sCmn.warping_Q16=complexity>=4 ? rate*983 : 0;
            s.sCmn.useCBR=frame%2;
            s.sCmn.speech_activity_Q8=(151*frame)%256;
            s.sCmn.input_quality_bands_Q15[0]=(1971*frame)%32768;
            s.sCmn.input_quality_bands_Q15[1]=(9023*frame)%32768;
            silk_control_SNR(&s.sCmn,3200+1000*frame);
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
            gain_hash=(gain_hash^s.sCmn.SNR_dB_Q7)*16777619u;
            gain_hash=add_float(gain_hash,c.coding_quality);
            for (int k=0; k<ms/5; k++) gain_hash=add_float(gain_hash,c.Gains[k]);
            int lpc_order=rate==16 ? 16 : 10, subframe=5*rate, blocks=ms/5;
            for(int j=0; j<lpc_order; j++) {
                c.PredCoef[0][j]=c.PredCoef[1][j]=(j%2 ? -1 : 1)*((j+frame)%7)/64.0f;
            }
            float analysis[384];
            for(int k=0; k<blocks; k++) {
                float inverse=1/c.Gains[k];
                for(int i=0; i<subframe+lpc_order; i++)
                    analysis[k*(subframe+lpc_order)+i]=inverse*x[20*rate-lpc_order+k*subframe+i];
            }
            silk_residual_energy_FLP(c.ResNrg,analysis,c.PredCoef,c.Gains,subframe,blocks,lpc_order);
            s.sShape.LastGainIndex=frame%64;
            s.sCmn.nStatesDelayedDecision=decisions[complexity];
            s.sCmn.predictLPCOrder=lpc_order;
            s.sCmn.indices.NLSFInterpCoef_Q2=4;
            silk_process_gains_FLP(&s,&c,frame%2 ? CODE_CONDITIONALLY : CODE_INDEPENDENTLY);
            for(int k=0; k<blocks; k++) {
                quant_hash=(quant_hash^(uint32_t)c.GainsUnq_Q16[k])*16777619u;
                quant_hash=(quant_hash^(uint32_t)s.sCmn.indices.GainsIndices[k])*16777619u;
                quant_hash=add_float(quant_hash,c.Gains[k]);
            }
            for (int k=0; k<blocks; k++) {
                for (int j=0; j<s.sCmn.shapingLPCOrder; j++)
                    shape_hash=(shape_hash^(uint32_t)silk_float2int(c.AR[k*MAX_SHAPE_LPC_ORDER+j]*8192))*16777619u;
                shape_hash=add_float(shape_hash,c.Tilt[k]);
                shape_hash=(shape_hash^(uint32_t)silk_float2int(c.LF_AR_shp[k]*16384))*16777619u;
                shape_hash=(shape_hash^(uint32_t)silk_float2int(c.LF_MA_shp[k]*16384))*16777619u;
            }
            shape_hash=(shape_hash^(uint32_t)silk_float2int(c.Lambda*1024))*16777619u;
            opus_int8 pulses[320];
            s.sCmn.indices.Seed=frame%4;
            silk_NSQ_wrapper_FLP(&s,&c,&s.sCmn.indices,&quantizer,pulses,x+20*rate);
            pulse_hash=(pulse_hash^(uint32_t)s.sCmn.indices.Seed)*16777619u;
            for (int i=0; i<ms*rate; i++) pulse_hash=(pulse_hash^(uint32_t)pulses[i])*16777619u;
            quant_hash=(quant_hash^(uint32_t)s.sShape.LastGainIndex)*16777619u;
            hash=add_float(hash,c.predGain);
            for (int i=0; i<(22+ms)*rate; i++) hash=add_float(hash,residual[i]);
            hash=(hash^s.sCmn.indices.quantOffsetType)*16777619u;
        }
        printf("%d %d %08x %08x %08x %08x %08x\n",rate,ms,hash,gain_hash,quant_hash,shape_hash,pulse_hash);
    }
}
