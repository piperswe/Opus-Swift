/* Tiny legal output budgets on a freshly initialized Opus encoder. */
#include <stdio.h>
#include <stdint.h>
#include "opus.h"

int main(void) {
    int rates[] = {8000,12000,16000,24000,48000}, units[] = {1,2,4,8,16,24,32,40,48};
    int16_t pcm[11520] = {0};
    for (int r=0; r<5; r++) for (int ch=1; ch<=2; ch++) for (int vbr=0; vbr<2; vbr++) {
        uint32_t hash = 2166136261u;
        for (int i=0; i<9; i++) for (int capacity=1; capacity<=2; capacity++) {
            int error;
            OpusEncoder *encoder = opus_encoder_create(rates[r],ch,OPUS_APPLICATION_AUDIO,&error);
            unsigned char packet[2] = {0};
            if (error || opus_encoder_ctl(encoder,OPUS_SET_VBR(vbr))) return 1;
            int n = opus_encode(encoder,pcm,rates[r]/400*units[i],packet,capacity);
            if (units[i] == 40 && capacity == 1) {
                if (n != OPUS_BUFFER_TOO_SMALL) return 1;
            } else if (n < 1 || n > capacity) return 1;
            uint32_t range;
            if (opus_encoder_ctl(encoder,OPUS_GET_FINAL_RANGE(&range)) || range) return 1;
            hash = (hash ^ n)*16777619u;
            for (int b=0; b<n; b++) hash = (hash ^ packet[b])*16777619u;
            opus_encoder_destroy(encoder);
        }
        printf("%d %d %d %08x\n",rates[r],ch,vbr,hash);
    }
    return 0;
}
