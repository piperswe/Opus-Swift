#include "opus.h"
#include "opus_multistream.h"
#include "opus_projection.h"
#include <assert.h>
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

int main(void) {
    unsigned char map[] = {2,1,255,0,2}, matrix[] = {0,0,0,64,0,64,0,0};
    unsigned char hdr[8], packet[1500], combined[3010];
    int err;
    OpusMSDecoder *ms = opus_multistream_decoder_create(48000,5,2,1,map,&err);
    assert(err==0 && ms);
    OpusProjectionDecoder *pr = opus_projection_decoder_create(48000,2,1,1,matrix,8,&err);
    assert(err==0 && pr);
    OpusDecoder *mono = opus_decoder_create(48000,1,&err), *stereo=opus_decoder_create(48000,2,&err), *embedded;
    assert(mono && stereo && !err);
    assert(opus_multistream_decoder_ctl(ms,OPUS_MULTISTREAM_GET_DECODER_STATE(1,&embedded))==0 && embedded);
    while (fread(hdr,1,8,stdin)==8) {
        uint32_t size = 0;
        for (int i=0; i<4; i++) size=(size<<8)|hdr[i];
        assert(size>0 && size<sizeof(packet) && fread(packet,1,size,stdin)==size);
        /* The corpus generator emits one frame per packet. */
        assert((packet[0]&3)==0);
        unsigned len=size-1, pos=0;
        combined[pos++]=packet[0];
        if (len>=252) { unsigned first=252+(len%4); combined[pos++]=first; combined[pos++]=(len-first)/4; }
        else combined[pos++]=len;
        memcpy(combined+pos,packet+1,len); pos+=len;
        memcpy(combined+pos,packet,size); pos+=size;
        float a[1920], b[960], out[4800], proj[1920];
        assert(opus_decode_float(stereo,packet,size,a,960,0)==960);
        assert(opus_decode_float(mono,packet,size,b,960,0)==960);
        assert(opus_multistream_decode_float(ms,combined,pos,out,960,0)==960);
        assert(opus_projection_decode_float(pr,packet,size,proj,960,0)==960);
        for (int i=0;i<960;i++) {
            assert(out[5*i]==b[i] && out[5*i+1]==a[2*i+1] && out[5*i+2]==0);
            assert(out[5*i+3]==a[2*i] && out[5*i+4]==b[i]);
            assert(proj[2*i]==0.5f*a[2*i+1] && proj[2*i+1]==0.5f*a[2*i]);
        }
        opus_uint32 range;
        assert(opus_projection_decoder_ctl(pr,OPUS_GET_FINAL_RANGE(&range))==0);
        printf("%u\n",range);
    }
    opus_multistream_decoder_destroy(ms); opus_projection_decoder_destroy(pr);
    opus_decoder_destroy(stereo); opus_decoder_destroy(mono);
    return ferror(stdin);
}
