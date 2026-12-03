/* Exercise fixed long-term prediction, quantization and loss-dependent scaling. */
#include "config.h"
#include "fixed/main_FIX.h"
#include <stdint.h>
#include <stdio.h>

int main(void) {
    for (int rate=8; rate<=16; rate+=4) for (int blocks=2; blocks<=4; blocks+=2) {
        int length=5*rate;
        opus_int32 sum=0;
        uint32_t seed=42;
        for (int frame=0; frame<128; frame++) {
            silk_encoder_state_FIX s={0};
            silk_encoder_control_FIX c={0};
            opus_int16 samples[720], weights[20];
            opus_int32 matrix[100], vector[20];
            opus_int8 indices[4], book;
            int lags[4], period=rate*(3+frame%14);
            for (int i=0; i<(20+5*blocks)*rate+5; i++) {
                seed=1664525u*seed+1013904223u;
                int noise=(int16_t)(seed>>16);
                samples[i]=frame%7==0 ? noise : noise/(4+frame%16)+18000*(i%period)/period-9000;
            }
            for (int k=0; k<blocks; k++) lags[k]=period+(frame+k)%3-1;
            silk_find_LTP_FIX(matrix,vector,samples+20*rate,lags,length,blocks,0);
            silk_quant_LTP_gains(weights,indices,&book,&sum,&c.LTPredCodGain_Q7,matrix,vector,length,blocks,0);
            s.sCmn.PacketLoss_perc=frame%31;
            s.sCmn.nFramesPerPacket=1+frame%3;
            s.sCmn.LBRR_flag=frame%2;
            s.sCmn.SNR_dB_Q7=128*(10+frame%30);
            silk_LTP_scale_ctrl_FIX(&s,&c,CODE_INDEPENDENTLY);
            printf("%d %d %d %d %d %d %d",rate,blocks,frame,book,sum,c.LTPredCodGain_Q7,s.sCmn.indices.LTP_scaleIndex);
            for (int k=0; k<blocks; k++) printf(" %d",indices[k]);
            putchar('\n');
        }
    }
}
