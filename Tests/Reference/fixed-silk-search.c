/* Independent pitch/voicing oracle for all fixed-point SILK frame geometries. */
#include "config.h"
#include "fixed/main_FIX.h"
#include <stdint.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    for (int rate=8; rate<=16; rate+=4) for (int blocks=2; blocks<=4; blocks+=2) {
        opus_int16 signal[640]={0};
        int corr=0;
        uint32_t seed=42;
        int prev=0, time=0;
        for (int frame=0; frame<120; frame++) {
            int length=5*rate*blocks, period=rate*(3+(frame/8)%14);
            memmove(signal, signal+length, 20*rate*sizeof(*signal));
            for (int i=0; i<length; i++,time++) {
                seed=1664525u*seed+1013904223u;
                int noise=(int16_t)(seed>>16);
                int saw=18000*(time%period)/period-9000;
                signal[20*rate+i]=frame%24<6 ? noise/2 : (frame%24<10 ? 0 : saw+noise/(8+frame%40));
            }
            opus_int pitch[4]={0};
            opus_int16 lag;
            opus_int8 contour;
            int first=(frame%3+5)*65536/8, last=(frame%7+5)*8192/20;
            int unvoiced=silk_pitch_analysis_core(signal,pitch,&lag,&contour,&corr,prev,first,last,rate,frame%3,blocks,0);
            printf("%d %d %d %d %d %d %d",rate,blocks,frame,unvoiced,lag,contour,corr);
            for (int k=0; k<blocks; k++) printf(" %d",pitch[k]);
            putchar('\n');
            prev=pitch[blocks-1];
        }
    }
    return 0;
}
