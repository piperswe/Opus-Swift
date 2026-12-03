/* Measure the end-to-end lag of a band-limited noise burst through the public API. */
#include "opus.h"
#include <assert.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

int main(void) {
    const int rates[] = {8000,12000,16000,24000,48000};
    for (int r=0; r<5; r++) for (int ms=10; ms<=20; ms+=10) {
        int rate=rates[r], n=ms*rate/1000, count=rate/2, error;
        int bandwidth=rate==8000 ? OPUS_BANDWIDTH_NARROWBAND :
                      rate==12000 ? OPUS_BANDWIDTH_MEDIUMBAND : OPUS_BANDWIDTH_WIDEBAND;
        OpusEncoder *enc=opus_encoder_create(rate,1,OPUS_APPLICATION_AUDIO,&error);
        assert(enc && error==OPUS_OK);
        OpusDecoder *dec=opus_decoder_create(rate,1,&error);
        assert(dec && error==OPUS_OK);
        assert(opus_encoder_ctl(enc,11002,1000)==OPUS_OK); /* OPUS_SET_FORCE_MODE, MODE_SILK_ONLY */
        assert(opus_encoder_ctl(enc,OPUS_SET_BANDWIDTH(bandwidth))==OPUS_OK);
        assert(opus_encoder_ctl(enc,OPUS_SET_BITRATE(40000))==OPUS_OK);
        assert(opus_encoder_ctl(enc,OPUS_SET_VBR(0))==OPUS_OK);
        int lookahead;
        assert(opus_encoder_ctl(enc,OPUS_GET_LOOKAHEAD(&lookahead))==OPUS_OK);
        int16_t *in=calloc(count,sizeof(*in)), *out=calloc(count,sizeof(*out));
        assert(in && out);
        uint32_t seed=42;
        int a=0,b=0;
        for(int i=0; i<count; i++) {
            seed=1664525*seed+1013904223;
            a+=((int)(seed>>17)-16384-a)*4000/rate;
            b+=(a-b)*4000/rate;
            in[i]=2*b;
        }
        for(int i=0; i<count; i+=n) {
            unsigned char packet[1276];
            int bytes=opus_encode(enc,in+i,n,packet,sizeof(packet));
            assert(bytes>1 && (packet[0]>>3)<12 && opus_decode(dec,packet,bytes,out+i,n,0)==n);
        }
        double best=-1;
        int lag=0;
        for(int d=0; d<rate/80; d++) {
            double xy=0,xx=0,yy=0;
            for(int i=rate/10; i<count-rate/80; i++) {
                double x=in[i], y=out[i+d];
                xx+=x*x; xy+=x*y; yy+=y*y;
            }
            double score=xy/sqrt(xx*yy);
            if(score>best) {best=score; lag=d;}
        }
        assert(best>0.80);
        printf("%d %d %d %d\n",rate,ms,lookahead,lag);
        free(in); free(out);
        opus_decoder_destroy(dec); opus_encoder_destroy(enc);
    }
}
