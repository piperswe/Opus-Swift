/* Cross-decode independently generated custom CELT packets and check live copies. */
#include "opus_custom.h"
#include "opus_defines.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <assert.h>
static int word(FILE *stream,unsigned *value) {
    unsigned char bytes[4];
    if(fread(bytes,1,4,stream)!=4) return 0;
    *value=(unsigned)bytes[0]<<24|(unsigned)bytes[1]<<16|(unsigned)bytes[2]<<8|bytes[3];
    return 1;
}
static void put(unsigned value) {
    for (int shift=24;shift>=0;shift-=8) putchar((value>>shift)&255);
}
int main(int argc,char **argv) {
    if (argc!=5) return 2;
    int rate=atoi(argv[2]), ch=atoi(argv[3]), n=atoi(argv[4]), error;
    OpusCustomMode *mode=opus_custom_mode_create(rate,n,&error);
    assert(mode && error==0);
    opus_int16 pcm[2048], other[2048];
    unsigned char buf[241];
    int controls=!strcmp(argv[1],"--controls");
    int capacities=!strcmp(argv[1],"--capacities");
    if(!strcmp(argv[1],"-e") || controls || capacities) {
        OpusCustomEncoder *enc=opus_custom_encoder_create(mode,ch,NULL);
        assert(enc);
        int size=opus_custom_encoder_get_size(mode,ch);
        OpusCustomEncoder *copy=malloc(size);
        int depth, disabled, unused;
        if (controls) {
            assert(opus_custom_encoder_ctl(enc,OPUS_GET_COMPLEXITY(&unused))==OPUS_UNIMPLEMENTED);
            assert(opus_custom_encoder_ctl(enc,OPUS_GET_LOOKAHEAD(&unused))==OPUS_UNIMPLEMENTED);
            assert(opus_custom_encoder_ctl(enc,OPUS_SET_BITRATE(500))==OPUS_BAD_ARG);
            assert(opus_custom_encoder_ctl(enc,OPUS_SET_PACKET_LOSS_PERC(101))==OPUS_BAD_ARG);
            assert(opus_custom_encoder_ctl(enc,OPUS_SET_LSB_DEPTH(7))==OPUS_BAD_ARG);
            assert(opus_custom_encoder_ctl(enc,OPUS_SET_PHASE_INVERSION_DISABLED(-1))==OPUS_BAD_ARG);
            assert(!opus_custom_encoder_ctl(enc,OPUS_GET_LSB_DEPTH(&depth)) && depth==24);
        }
        for (int j=0;j<(controls?48:15);j++) {
            if (controls) {
                if (j%8==0) {
                    assert(!opus_custom_encoder_ctl(enc,OPUS_SET_BITRATE(j>=8 && j<40 ? 44000 : OPUS_BITRATE_MAX)));
                    assert(!opus_custom_encoder_ctl(enc,OPUS_SET_VBR(j>=8 && j<40)));
                    assert(!opus_custom_encoder_ctl(enc,OPUS_SET_VBR_CONSTRAINT(j>=24)));
                    assert(!opus_custom_encoder_ctl(enc,OPUS_SET_PHASE_INVERSION_DISABLED(j>=16)));
                    assert(!opus_custom_encoder_ctl(enc,OPUS_SET_PACKET_LOSS_PERC(j)));
                    assert(!opus_custom_encoder_ctl(enc,OPUS_SET_LSB_DEPTH(8+j/8)));
                    assert(!opus_custom_encoder_ctl(enc,OPUS_SET_COMPLEXITY(j/8+3)));
                }
                if(j==29) assert(!opus_custom_encoder_ctl(enc,OPUS_RESET_STATE));
                assert(!opus_custom_encoder_ctl(enc,OPUS_GET_LSB_DEPTH(&depth)) && depth==8+j/8);
                assert(!opus_custom_encoder_ctl(enc,OPUS_GET_PHASE_INVERSION_DISABLED(&disabled)) && disabled==(j>=16));
            }
            for(int i=0;i<ch*n;i++) pcm[i]=((i+j*n)%373-186)*92;
            /* Exercise the minimum legal length and then resume ordinary frames. */
            const int limits[] = {2,3,4,5,8,16,64,241};
            int capacity = capacities ? limits[j%8] : (int)sizeof(buf);
            memcpy(copy,enc,size);
            int len=opus_custom_encode(enc,pcm,n,buf,capacity);
            unsigned char duplicate[241];
            assert(len>0 && len<=capacity && opus_custom_encode(copy,pcm,n,duplicate,capacity)==len && !memcmp(buf,duplicate,len));
            opus_uint32 range;
            assert(!opus_custom_encoder_ctl(enc,OPUS_GET_FINAL_RANGE(&range)));
            put(len); put(range); fwrite(buf,1,len,stdout);
        }
        free(copy); opus_custom_encoder_destroy(enc);
    } else {
        OpusCustomDecoder *dec=opus_custom_decoder_create(mode,ch,NULL);
        assert(dec);
        int phase,complexity,lookahead;
        assert(!opus_custom_decoder_ctl(dec,OPUS_GET_PHASE_INVERSION_DISABLED(&phase)) && phase==(ch==1));
        assert(!opus_custom_decoder_ctl(dec,OPUS_GET_LOOKAHEAD(&lookahead)) && lookahead>0);
        assert(!opus_custom_decoder_ctl(dec,OPUS_SET_COMPLEXITY(4)));
        assert(!opus_custom_decoder_ctl(dec,OPUS_GET_COMPLEXITY(&complexity)) && complexity==4);
        assert(!opus_custom_decoder_ctl(dec,OPUS_SET_PHASE_INVERSION_DISABLED(0)));
        assert(!opus_custom_decoder_ctl(dec,OPUS_RESET_STATE));
        assert(!opus_custom_decoder_ctl(dec,OPUS_GET_PHASE_INVERSION_DISABLED(&phase)) && phase==0);
        assert(!opus_custom_decoder_ctl(dec,OPUS_SET_PHASE_INVERSION_DISABLED(ch==1)));
        int size=opus_custom_decoder_get_size(mode,ch);
        OpusCustomDecoder *copy=malloc(size);
        unsigned len,range;
        while(word(stdin,&len)) {
            assert(word(stdin,&range) && len<=sizeof(buf) && fread(buf,1,len,stdin)==len);
            memcpy(copy,dec,size);
            int count=opus_custom_decode(dec,buf,len,pcm,n);
            assert(count==n && opus_custom_decode(copy,buf,len,other,n)==n && !memcmp(pcm,other,ch*n*2));
            opus_uint32 actual;
            assert(!opus_custom_decoder_ctl(dec,OPUS_GET_FINAL_RANGE(&actual)));
            if (range!=actual) { fprintf(stderr,"Range expected %08x, got %08x\n",range,actual); return 1; }
            fwrite(pcm,2,n*ch,stdout);
        }
        free(copy); opus_custom_decoder_destroy(dec);
    }
    opus_custom_mode_destroy(mode);
    return 0;
}
