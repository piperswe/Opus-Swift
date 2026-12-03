#include "opus.h"
#include "opus_multistream.h"
#include "opus_projection.h"
#include <assert.h>
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

static void check_recovery_capacity(const unsigned char *packet, int bytes) {
    const int rates[] = {8000, 12000, 16000, 24000, 48000};
    unsigned char mapping[] = {0, 1}, matrix[] = {0, 64, 0, 0, 0, 0, 0, 64};
    float floats[2 * (5760 + 1)];
    opus_int16 shorts[2 * (5760 + 1)];
    for (size_t i = 0; i < sizeof(rates) / sizeof(*rates); i++) {
        int rate = rates[i], duration = rate / 50, limit = 6 * duration, error;
        OpusMSDecoder *ms = opus_multistream_decoder_create(rate, 2, 1, 1, mapping, &error);
        assert(ms && error == OPUS_OK);
        OpusProjectionDecoder *pr = opus_projection_decoder_create(rate, 2, 1, 1, matrix, sizeof(matrix), &error);
        assert(pr && error == OPUS_OK);
        assert(opus_multistream_decode_float(ms, packet, bytes, floats, duration, 0) == duration);
        assert(opus_projection_decode(pr, packet, bytes, shorts, duration, 0) == duration);

        int ms_size = opus_multistream_decoder_get_size(1, 1);
        int pr_size = opus_projection_decoder_get_size(2, 1, 1);
        OpusMSDecoder *ms_copy = malloc(ms_size);
        OpusProjectionDecoder *pr_copy = malloc(pr_size);
        assert(ms_copy && pr_copy);
        memcpy(ms_copy, ms, ms_size);
        memcpy(pr_copy, pr, pr_size);
        opus_multistream_decoder_destroy(ms);
        opus_projection_decoder_destroy(pr);

        /* Validate the entire following packet before attempting FEC. */
        assert(opus_multistream_decode(ms_copy, packet, bytes, shorts, duration / 2, 1) == OPUS_BUFFER_TOO_SMALL);
        assert(opus_projection_decode_float(pr_copy, packet, bytes, floats, duration - 1, 1) == OPUS_BUFFER_TOO_SMALL);
        assert(opus_multistream_decode(ms_copy, packet, bytes, shorts, duration + 1, 1) == OPUS_BAD_ARG);
        assert(opus_projection_decode_float(pr_copy, packet, bytes, floats, duration + 1, 1) == OPUS_BAD_ARG);

        /* A larger buffer has room for at most 120 ms of PLC or FEC. */
        floats[2 * limit] = -123.5f;
        shorts[2 * limit] = 12345;
        for (int fec = 0; fec <= 1; fec++) {
            const unsigned char *data = fec ? packet : NULL;
            int length = fec ? bytes : 0;
            assert(opus_multistream_decode_float(ms_copy, data, length, floats, limit + 1, fec) == limit);
            assert(opus_projection_decode(pr_copy, data, length, shorts, limit + 1, fec) == limit);
            assert(floats[2 * limit] == -123.5f && shorts[2 * limit] == 12345);
        }
        free(ms_copy);
        free(pr_copy);
    }
}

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
    int checked_capacity = 0;
    while (fread(hdr,1,8,stdin)==8) {
        uint32_t size = 0;
        for (int i=0; i<4; i++) size=(size<<8)|hdr[i];
        assert(size>0 && size<sizeof(packet) && fread(packet,1,size,stdin)==size);
        if (!checked_capacity) {
            check_recovery_capacity(packet, (int)size);
            checked_capacity = 1;
        }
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
    return ferror(stdin) || !checked_capacity;
}
