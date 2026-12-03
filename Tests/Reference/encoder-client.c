/* Live-copy test for both the caller-owned and library-allocated encoder. */
#include "opus.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    const int dred = argc == 2 && !strcmp(argv[1], "--dred");
    const int speech = dred || (argc == 2 && !strcmp(argv[1], "--speech"));
    if (argc != 1 && !speech) return 2;
    const int application = speech ? OPUS_APPLICATION_VOIP : OPUS_APPLICATION_RESTRICTED_LOWDELAY;
    const int bitrate = dred ? 40000 : (speech ? 20000 : 96000);
    const int channels = 2, size = opus_encoder_get_size(channels);
    OpusEncoder *state = malloc(size), *copy = malloc(size);
    int error;
    OpusEncoder *heap = opus_encoder_create(48000, channels, application, &error);
    assert(size > 0 && state && copy && heap && error == OPUS_OK);
    assert(opus_encoder_init(state,48000,channels,application) == OPUS_OK);
    assert(opus_encoder_ctl(state,OPUS_SET_VBR(0)) == OPUS_OK && opus_encoder_ctl(heap,OPUS_SET_VBR(0)) == OPUS_OK);
    assert(opus_encoder_ctl(state,OPUS_SET_BITRATE(bitrate)) == OPUS_OK && opus_encoder_ctl(heap,OPUS_SET_BITRATE(bitrate)) == OPUS_OK);
    if (dred) {
        OpusEncoder *encoders[] = {state,heap};
        for (int i=0;i<2;i++) {
            int duration;
            assert(opus_encoder_ctl(encoders[i],OPUS_SET_DRED_DURATION(20)) == OPUS_OK);
            assert(opus_encoder_ctl(encoders[i],OPUS_GET_DRED_DURATION(&duration)) == OPUS_OK && duration == 20);
            assert(opus_encoder_ctl(encoders[i],OPUS_SET_INBAND_FEC(1)) == OPUS_OK);
            assert(opus_encoder_ctl(encoders[i],OPUS_SET_PACKET_LOSS_PERC(20)) == OPUS_OK);
        }
    }
    short pcm[1920];
    unsigned char a[1500], b[1500];
    while (fread(pcm,sizeof(short),1920,stdin)==1920) {
        memcpy(copy,state,size);
        int n = opus_encode(state,pcm,960,a,sizeof(a));
        assert(n == bitrate/400);
        assert(opus_encoder_ctl(state,OPUS_RESET_STATE) == OPUS_OK);
        assert(opus_encode(copy,pcm,960,b,sizeof(b)) == n && !memcmp(a,b,n));
        memcpy(state,copy,size);
        assert(opus_encode(heap,pcm,960,b,sizeof(b)) == n && !memcmp(a,b,n));
        opus_uint32 range;
        assert(opus_encoder_ctl(copy,OPUS_GET_FINAL_RANGE(&range)) == OPUS_OK);
        unsigned char header[8] = {0,0,0,(unsigned char)n,range>>24,range>>16,range>>8,range};
        assert(fwrite(header,1,8,stdout)==8 && fwrite(a,1,n,stdout)==(size_t)n);
    }
    free(copy); free(state); opus_encoder_destroy(heap);
    return ferror(stdin);
}
