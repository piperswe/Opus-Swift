/* Decode known 16 kHz WB packets, then recover two losses using deep PLC
   or the supplied DRED packet. Check range and live state copies. */
#include "opus.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    if (argc != 4 && argc != 5) return 2;
    FILE *stream=fopen(argv[1],"rb"), *dredfile=fopen(argv[2],"rb");
    if (!stream || !dredfile) return 1;
    int err, use_dred=atoi(argv[3]), rate=16000, frame=320;
    OpusDecoder *decoder=opus_decoder_create(rate,1,&err);
    if (!decoder || err || opus_decoder_ctl(decoder,OPUS_SET_COMPLEXITY(argc==5 ? atoi(argv[4]) : 5))) return 1;
    int size=opus_decoder_get_size(1);
    OpusDecoder *copy=malloc(size);
    OpusDREDDecoder *dd=opus_dred_decoder_create(&err);
    OpusDRED *redundancy=opus_dred_alloc(&err), *processed=opus_dred_alloc(&err);
    if (!dd || !redundancy || !processed || !copy) return 1;
    unsigned char packet[1500], header[8];
    int packet_size=fread(packet,1,sizeof(packet),dredfile), end;
    int available=opus_dred_parse(dd,redundancy,packet,packet_size,rate,rate,&end,1);
    if (available < 2*frame || opus_dred_process(dd,redundancy,processed)) return 1;
    opus_int16 audio[320], duplicate[320];
    for (int repeat=0;repeat<6;repeat++) {
        rewind(stream);
        while (fread(header,1,8,stream)==8) {
            unsigned length=(header[0]<<24)|(header[1]<<16)|(header[2]<<8)|header[3];
            if (length>sizeof(packet) || fread(packet,1,length,stream)!=length ||
                opus_decode(decoder,packet,length,audio,frame,0)!=frame) return 1;
            if (argc==5 && fwrite(audio,sizeof(*audio),frame,stdout)!=(size_t)frame) return 1;
        }
    }
    for (int i=0;i<5;i++) {
        memcpy(copy,decoder,size);
        int n=use_dred ? opus_decoder_dred_decode(decoder,processed,available-i*frame,audio,frame) :
                         opus_decode(decoder,NULL,0,audio,frame,0);
        int m=use_dred ? opus_decoder_dred_decode(copy,processed,available-i*frame,duplicate,frame) :
                         opus_decode(copy,NULL,0,duplicate,frame,0);
        if (n!=frame || m!=frame || memcmp(audio,duplicate,sizeof(audio)) ||
            fwrite(audio,sizeof(*audio),frame,stdout)!=(size_t)frame) return 1;
    }
    rewind(stream);
    if (fread(header,1,8,stream)!=8 || header[0] || header[1]) return 1;
    int length=header[2]*256+header[3];
    if (length>1500 || fread(packet,1,length,stream)!=(size_t)length ||
        opus_decode(decoder,packet,length,audio,frame,0)!=frame ||
        fwrite(audio,sizeof(*audio),frame,stdout)!=(size_t)frame) return 1;
    free(copy); opus_decoder_destroy(decoder);
    opus_dred_decoder_destroy(dd); opus_dred_free(redundancy); opus_dred_free(processed);
    fclose(stream); fclose(dredfile);
    return 0;
}
