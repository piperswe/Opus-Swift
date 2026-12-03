/* Capture the RDOVAE encoder extension independently of the main bitrate allocation. */
#include <stdio.h>
#include <string.h>
#include "dred_encoder.h"

int main(void) {
    int rates[] = {8000, 12000, 16000, 24000, 48000};
    for (int r=0;r<5;r++) for (int channels=1;channels<=2;channels++) {
        int rate=rates[r], samples=rate/50;
        unsigned char activity[424] = {0};
        DREDEnc encoder;
        dred_encoder_init(&encoder,rate,channels);
        for (int frame=0;frame<12;frame++) {
            float pcm[1920];
            for (int i=0;i<samples*channels;i++) {
                int n=i+frame*samples*channels;
                pcm[i]=((n%317-158)*65+(n%161-80)*32)/32768.f;
            }
            dred_compute_latents(&encoder,pcm,samples,0,0);
            memmove(activity+8,activity,sizeof(activity)-8);
            memset(activity,1,8);
            unsigned char packet[96];
            int size=dred_encode_silk_frame(&encoder,packet,6,96,6,3,15,activity,0);
            if (size < 0 || fputc(size,stdout)==EOF || fwrite(packet,1,size,stdout)!=(size_t)size) return 1;
        }
    }
    return 0;
}
