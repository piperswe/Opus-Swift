/* Exercise multi-stream layouts, copy a live projection encoder, emit the
   negotiated channel mapping and Q15 demixing matrix for a C/Swift diff. */
#include "opus_multistream.h"
#include "opus_projection.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(void) {
    const int app = OPUS_APPLICATION_RESTRICTED_LOWDELAY;
    int streams, coupled, err;
    unsigned char map[8], packet[2048], duplicate[2048];
    opus_int16 pcm[38*120], output[38*120];
    for (int i=0; i<38*120; i++) pcm[i] = i*911%15001-7500;
    for (int ch=1; ch<=8; ch++) {
        OpusMSEncoder *enc = opus_multistream_surround_encoder_create(48000,ch,1,&streams,&coupled,map,app,&err);
        assert(enc && !err);
        OpusMSDecoder *dec = opus_multistream_decoder_create(48000,ch,streams,coupled,map,&err);
        assert(dec && !err);
        assert(fwrite(map,1,ch,stdout)==(size_t)ch);
        assert(!opus_multistream_encoder_ctl(enc, OPUS_SET_VBR(0)));
        assert(!opus_multistream_encoder_ctl(enc, OPUS_SET_BITRATE(64000*ch)));
        OpusEncoder *sub;
        assert(!opus_multistream_encoder_ctl(enc, OPUS_MULTISTREAM_GET_ENCODER_STATE(streams-1, &sub)) && sub);
        int bytes=opus_multistream_encode(enc,pcm,120,packet,sizeof(packet));
        assert(bytes==20*ch && opus_multistream_decode(dec,packet,bytes,output,120,0)==120);
        opus_uint32 a,b;
        assert(!opus_multistream_encoder_ctl(enc,OPUS_GET_FINAL_RANGE(&a)));
        assert(!opus_multistream_decoder_ctl(dec,OPUS_GET_FINAL_RANGE(&b)) && a==b);
        int size = opus_multistream_surround_encoder_get_size(ch,1);
        OpusMSEncoder *copy = malloc(size);
        assert(copy);
        memcpy(copy,enc,size);
        bytes = opus_multistream_encode(enc,pcm,120,packet,sizeof(packet));
        assert(bytes>0 && !opus_multistream_encoder_ctl(enc,OPUS_RESET_STATE));
        assert(opus_multistream_encode(copy,pcm,120,duplicate,sizeof(duplicate))==bytes);
        assert(!memcmp(packet,duplicate,bytes));
        free(copy);
        opus_multistream_encoder_destroy(enc);
        opus_multistream_decoder_destroy(dec);
    }
    static const int layouts[] = {4,6,9,11,16,18,25,27,36,38};
    for (int k=0; k<10; k++) {
        int ch=layouts[k], size=opus_projection_ambisonics_encoder_get_size(ch,3), matrix_size, gain;
        OpusProjectionEncoder *enc=malloc(size), *copy=malloc(size);
        assert(enc && copy && !opus_projection_ambisonics_encoder_init(enc,48000,ch,3,&streams,&coupled,app));
        assert(!opus_projection_encoder_ctl(enc, OPUS_PROJECTION_GET_DEMIXING_MATRIX_SIZE(&matrix_size)));
        assert(!opus_projection_encoder_ctl(enc, OPUS_PROJECTION_GET_DEMIXING_MATRIX_GAIN(&gain)));
        assert(matrix_size==2*ch*ch && gain==(ch==9||ch==11?3050:0));
        unsigned char *matrix=malloc(matrix_size);
        assert(matrix && !opus_projection_encoder_ctl(enc, OPUS_PROJECTION_GET_DEMIXING_MATRIX(matrix,matrix_size)));
        assert(fwrite(matrix,1,matrix_size,stdout)==(size_t)matrix_size);
        OpusProjectionDecoder *dec=opus_projection_decoder_create(48000,ch,streams,coupled,matrix,matrix_size,&err);
        assert(dec && !err);
        assert(!opus_projection_encoder_ctl(enc, OPUS_SET_VBR(0)));
        assert(!opus_projection_encoder_ctl(enc, OPUS_SET_BITRATE(64000*ch)));
        assert(opus_projection_encode(enc,pcm,120,packet,sizeof(packet))==20*ch);
        memcpy(copy,enc,size);
        for (int i=0;i<120*ch;i++) pcm[i]=-pcm[i];
        int bytes=opus_projection_encode(enc,pcm,120,packet,sizeof(packet));
        assert(bytes==20*ch && opus_projection_encode(copy,pcm,120,duplicate,sizeof(duplicate))==bytes);
        assert(!memcmp(packet,duplicate,bytes));
        assert(opus_projection_decode(dec,packet,bytes,output,120,0)==120);
        free(enc); free(copy); free(matrix);
        opus_projection_decoder_destroy(dec);
    }
    return 0;
}
