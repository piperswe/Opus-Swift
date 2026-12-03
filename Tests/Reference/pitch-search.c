/* Independent pitch/voicing oracle for all floating-point SILK frame geometries. */
#include "main_FLP.h"
#include <stdint.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    for (int rate=8; rate<=16; rate+=4) for (int blocks=2; blocks<=4; blocks+=2) {
        float signal[640]={0}, corr=0;
        uint32_t seed=42;
        int prev=0, time=0;
        for (int frame=0; frame<120; frame++) {
            int length=5*rate*blocks, period=rate*(3+(frame/8)%14);
            memmove(signal, signal+length, 20*rate*sizeof(float));
            for (int i=0; i<length; i++,time++) {
                seed=1664525u*seed+1013904223u;
                int noise=(int16_t)(seed>>16);
                int saw=18000*(time%period)/period-9000;
                signal[20*rate+i]=frame%24<6 ? noise/2 : (frame%24<10 ? 0 : saw+noise/(8+frame%40));
            }
            opus_int pitch[4]={0};
            opus_int16 lag;
            opus_int8 contour;
            float first=(frame%3+5)/8.f, last=(frame%7+5)/20.f;
            int unvoiced=silk_pitch_analysis_core_FLP(signal,pitch,&lag,&contour,&corr,prev,first,last,rate,frame%3,blocks,0);
            uint32_t bits;
            memcpy(&bits,&corr,sizeof(bits));
            printf("%d %d %d %d %d %d %08x",rate,blocks,frame,unvoiced,lag,contour,bits);
            for (int k=0; k<blocks; k++) printf(" %d",pitch[k]);
            putchar('\n');
            prev=pitch[blocks-1];
        }
    }
    return 0;
}
