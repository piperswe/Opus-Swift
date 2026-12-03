/* Capture the RDOVAE encoder extension independently of the main bitrate allocation. */
#include <stdio.h>
#include <string.h>
#include "dred_encoder.h"

int main(int argc, char **argv) {
    int long_frames = argc == 2 && strcmp(argv[1], "--long") == 0;
    if (argc != 1 && !long_frames) return 1;
    int rates[] = {8000, 12000, 16000, 24000, 48000};
    for (int r=0;r<5;r++) for (int channels=1;channels<=2;channels++) {
        int rate=rates[r], position=0;
        unsigned char activity[424] = {0};
        DREDEnc encoder;
        dred_encoder_init(&encoder,rate,channels);
        for (int frame=0;frame<12;frame++) {
            int samples = (rate/50) * (long_frames ? 2 + frame%2 : 1);
            int ticks = samples*400/rate;
            float pcm[5760];
            for (int i=0;i<samples*channels;i++) {
                int n=i+position;
                pcm[i]=((n%317-158)*65+(n%161-80)*32)/32768.f;
            }
            position += samples*channels;
            dred_compute_latents(&encoder,pcm,samples,0,0);
            memmove(activity+ticks,activity,sizeof(activity)-ticks);
            memset(activity,1,ticks);
            unsigned char packet[96];
            int size=dred_encode_silk_frame(&encoder,packet,6,96,6,3,15,activity,0);
            if (size < 0 || fputc(size,stdout)==EOF || fwrite(packet,1,size,stdout)!=(size_t)size) return 1;
        }
    }
    return 0;
}
