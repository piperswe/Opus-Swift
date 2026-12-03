/* Feed an arbitrary opus_demo packet stream through a repeatable loss pattern. */
#include "opus.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
int main(int argc, char **argv) {
    if (argc != 4) return 2;
    const int rate = atoi(argv[1]), channels = atoi(argv[2]), fec = atoi(argv[3]);
    int result;
    OpusDecoder *dec = opus_decoder_create(rate,channels,&result);
    if (!dec) return 1;
    unsigned char hdr[8], packet[1500];
    opus_int16 pcm[11520];
    int last = rate/50;
    for (int frame=0; fread(hdr,1,8,stdin)==8; frame++) {
        unsigned len = 0;
        for (int i=0; i<4; i++) len = (len<<8) | hdr[i];
        if (len > sizeof(packet) || fread(packet,1,len,stdin)!=len) return 1;
        int lost = frame%12==4 || frame%12==5;
        int count = opus_packet_get_nb_samples(packet,len,rate);
        if (count < 1) return 1;
        if (lost && fec && frame%12==4) { last=count; continue; }
        if (lost && fec) {
            result=opus_decode(dec,packet,len,pcm,last,1);
            if (result!=last || fwrite(pcm,channels*sizeof(*pcm),result,stdout)!=(size_t)result) return 1;
        }
        result=opus_decode(dec,lost&&!fec?NULL:packet,lost&&!fec?0:len,pcm,count,0);
        if (result!=count || fwrite(pcm,channels*sizeof(*pcm),result,stdout)!=(size_t)result) return 1;
    }
    opus_decoder_destroy(dec);
    return ferror(stdin);
}
