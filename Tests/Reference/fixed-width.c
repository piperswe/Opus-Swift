/* Encoder stereo-width smoothing, including right/left imbalance and silence. */
#include "src/opus_encoder.c"
#include <stdint.h>
#include <stdio.h>

int main(void) {
    const int rates[] = {8000,12000,16000,24000,48000};
    const int quarters[] = {1,2,4,8,16,24};
    uint32_t seed=42;
    for (int r=0; r<5; r++) {
        StereoWidthState state={0};
        for (int frame=0; frame<144; frame++) {
            int n=rates[r]/400*quarters[frame%6];
            opus_int16 pcm[5760];
            for (int i=0; i<n; i++) {
                seed=1664525u*seed+1013904223u;
                int l=(int16_t)(seed>>16);
                seed=1664525u*seed+1013904223u;
                int h=(int16_t)(seed>>16);
                pcm[2*i]=frame%9==0 ? 0 : l;
                pcm[2*i+1]=frame%9==0 ? 0 : (frame%9==1 ? l : h>>(frame%8));
            }
            int width=compute_stereo_width(pcm,n,rates[r],&state);
            printf("%d %d %d %d %d %d %d %d %d\n",rates[r],frame,n,width,state.XX,state.XY,state.YY,state.smoothed_width,state.max_follower);
        }
    }
}
