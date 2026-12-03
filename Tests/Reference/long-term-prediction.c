/* Quantized long-term predictors and filtered Burg input for deterministic voiced frames. */
#include "main_FLP.h"
#include <stdint.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    for (int rate=8; rate<=16; rate+=4) for (int blocks=2; blocks<=4; blocks+=2) {
        int length=5*rate, order=rate==16?16:10;
        int32_t sum=0; uint32_t seed=42;
        for (int frame=0; frame<64; frame++) {
            float signal[720], matrix[100], vector[20], weights[20], filtered[400], gain, inverse[4];
            int periods[4], period=rate*(3+frame%14);
            opus_int8 indices[4], book;
            int samples=(20+5*blocks)*rate+5;
            for (int i=0; i<samples; i++) {
                seed=1664525u*seed+1013904223u;
                signal[i]=(int16_t)(seed>>16)/(4+frame%16)+18000*(i%period)/period-9000;
            }
            for (int k=0; k<blocks; k++) { periods[k]=period+(frame+k)%3-1; inverse[k]=1.f/(float)(1+(frame+k)%7); }
            silk_find_LTP_FLP(matrix,vector,signal+20*rate,periods,length,blocks,0);
            silk_quant_LTP_gains_FLP(weights,indices,&book,&sum,&gain,matrix,vector,length,blocks,0);
            silk_LTP_analysis_filter_FLP(filtered,signal+20*rate-order,weights,periods,inverse,length,blocks,order);
            uint32_t hash=2166136261u;
            for (int i=0; i<blocks*(length+order); i++) {
                uint32_t bits; memcpy(&bits,filtered+i,sizeof(bits)); hash=(hash^bits)*16777619u;
            }
            printf("%d %d %d %d %d %d %08x",rate,blocks,frame,book,sum,(int)(gain*128),hash);
            for (int k=0; k<blocks; k++) printf(" %d",indices[k]);
            putchar('\n');
        }
    }
    return 0;
}
