/* Scalar Q12 comb filter with the release window, signed pre/postfilter
   coefficients and both in-place and out-of-place operation. */
#include "config.h"
#include "celt.h"
#include "modes.h"
#include <stdint.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    const CELTMode *mode=opus_custom_mode_create(48000,960,NULL);
    for (int feedback=0;feedback<2;feedback++) for (int sign=-1;sign<=1;sign+=2) {
        uint32_t seed=42;
        for (int frame=0;frame<48;frame++) {
            opus_int32 input[1024+240], output[1024+240];
            for (int i=0;i<1024+240;i++) {
                seed=1664525u*seed+1013904223u;
                input[i]=((int32_t)seed)>>3;
            }
            memcpy(output,input,sizeof(input));
            int t0=17+frame%11,t1=frame%4 ? 32+frame%47 : t0;
            int g0=sign*(frame%9)*3072,g1=frame%4 ? sign*((frame+3)%9)*3072 : g0;
            int tap0=frame%3,tap1=frame%4 ? (frame+1)%3 : tap0;
            comb_filter(output+1024,(feedback ? output : input)+1024,t0,t1,240,g0,g1,tap0,tap1,mode->window,120,0);
            uint32_t hash=2166136261u;
            for (int i=1024;i<1024+240;i++) hash=(hash^(uint32_t)output[i])*16777619u;
            printf("%u\n",hash);
        }
    }
}
