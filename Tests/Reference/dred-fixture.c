/* Encode non-silent input with the 1.5.2 DRED model and capture the latent
   decoder's output independently of the synthesis model. */
#include <stdio.h>
#include <stdlib.h>
#include "opus.h"
#include "dred_decoder.h"

int main(int argc,char **argv) {
    if (argc != 3) return 2;
    int err;
    OpusEncoder *encoder = opus_encoder_create(48000, 1, OPUS_APPLICATION_VOIP, &err);
    OpusDREDDecoder *decoder = opus_dred_decoder_create(&err);
    OpusDRED *dred = opus_dred_alloc(&err);
    if (!encoder || !decoder || !dred || opus_encoder_ctl(encoder, OPUS_SET_DRED_DURATION(20)) ||
        opus_encoder_ctl(encoder, OPUS_SET_BITRATE(64000)) ||
        opus_encoder_ctl(encoder, OPUS_SET_PACKET_LOSS_PERC(20))) return 1;
    for (int frame=0; frame<100; frame++) {
        short pcm[960];
        unsigned char packet[1500];
        for (int i=0;i<960;i++) {
            int s=frame*960+i;
            pcm[i]=(s%321-160)*60+(s%161-80)*40;
        }
        int size=opus_encode(encoder,pcm,960,packet,sizeof(packet)), end;
        if (size < 0) return 1;
        int samples=opus_dred_parse(decoder,dred,packet,size,48000,48000,&end,0);
        if (samples > 0 && dred->nb_latents >= 3) {
            FILE *a=fopen(argv[1],"wb"), *b=fopen(argv[2],"wb");
            if (!a || !b || fwrite(packet,1,size,a)!=(size_t)size) return 1;
            fprintf(b,"%d %d %d %d\n",samples,end,dred->nb_latents,dred->dred_offset);
            for (int i=0;i<DRED_STATE_DIM;i++) fprintf(b,"%.9g\n",dred->state[i]);
            for (int i=0;i<dred->nb_latents*DRED_LATENT_DIM;i++) fprintf(b,"%.9g\n",dred->latents[i]);
            for (int i=0;i<dred->nb_latents*4*DRED_NUM_FEATURES;i++) fprintf(b,"%.9g\n",dred->fec_features[i]);
            opus_encoder_destroy(encoder); opus_dred_free(dred); opus_dred_decoder_destroy(decoder);
            return fclose(a) || fclose(b);
        }
    }
    return 1;
}
