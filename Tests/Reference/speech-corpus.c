/* Seeded 16 kHz wideband SILK corpus. Each record uses the release demo format. */
#include "opus.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void word(uint32_t value) {
    for (int shift=24; shift>=0; shift-=8) assert(putchar((value>>shift)&255)!=EOF);
}

static void bandwidth_switch(void) {
    int error;
    OpusEncoder *encoder = opus_encoder_create(12000, 2, OPUS_APPLICATION_VOIP, &error);
    assert(encoder && error == OPUS_OK);
    assert(!opus_encoder_ctl(encoder, OPUS_SET_FORCE_CHANNELS(2)));
    assert(!opus_encoder_ctl(encoder, OPUS_SET_BANDWIDTH(OPUS_BANDWIDTH_MEDIUMBAND)));
    assert(!opus_encoder_ctl(encoder, OPUS_SET_BITRATE(16000)));
    assert(!opus_encoder_ctl(encoder, OPUS_SET_COMPLEXITY(4)));
    assert(!opus_encoder_ctl(encoder, OPUS_SET_SIGNAL(OPUS_SIGNAL_VOICE)));
    for (int frame = 0; frame < 220; frame++) {
        if (frame == 8) {
            assert(!opus_encoder_ctl(encoder, OPUS_SET_BITRATE(6000)));
            assert(!opus_encoder_ctl(encoder, OPUS_SET_BANDWIDTH(OPUS_BANDWIDTH_NARROWBAND)));
        }
        opus_int16 pcm[480];
        for (int i = 0; i < 480; i++) pcm[i] = ((frame*480+i)%123-61)*7;
        unsigned char packet[1276];
        opus_uint32 range;
        int bytes = opus_encode(encoder, pcm, 240, packet, sizeof(packet));
        assert(bytes > 0 && !opus_encoder_ctl(encoder, OPUS_GET_FINAL_RANGE(&range)));
        word(bytes); word(range);
        assert(fwrite(packet,1,bytes,stdout)==(size_t)bytes);
    }
    opus_encoder_destroy(encoder);
}

/* Force the internal rate down while SILK's bandwidth filter is still active. */
static void active_filter_rate_change(void) {
    int error;
    OpusEncoder *encoder = opus_encoder_create(48000, 1, OPUS_APPLICATION_VOIP, &error);
    assert(encoder && error == OPUS_OK);
    assert(!opus_encoder_ctl(encoder, 11002, 1000)); /* MODE_SILK_ONLY */
    assert(!opus_encoder_ctl(encoder, OPUS_SET_BITRATE(19000)));
    assert(!opus_encoder_ctl(encoder, OPUS_SET_COMPLEXITY(1)));
    assert(!opus_encoder_ctl(encoder, OPUS_SET_BANDWIDTH(OPUS_BANDWIDTH_WIDEBAND)));
    uint32_t seed = 42;
    for (int frame = 0; frame < 80; frame++) {
        if (frame == 5) assert(!opus_encoder_ctl(encoder, OPUS_SET_BANDWIDTH(OPUS_BANDWIDTH_NARROWBAND)));
        if (frame == 35) {
            assert(!opus_encoder_ctl(encoder, OPUS_SET_VBR(0)));
            assert(!opus_encoder_ctl(encoder, OPUS_SET_BITRATE(6000)));
            assert(!opus_encoder_ctl(encoder, OPUS_SET_PREDICTION_DISABLED(1)));
        }
        int samples = frame < 35 ? 960 : 1920;
        opus_int16 pcm[1920];
        for (int i = 0; i < samples; i++) {
            seed = 1664525u*seed + 1013904223u;
            pcm[i] = frame < 7 || frame >= 22 ? (int)(seed >> 16)/3 - 10000 : 0;
        }
        unsigned char packet[1276];
        int bytes = opus_encode(encoder, pcm, samples, packet, sizeof(packet));
        opus_uint32 range;
        assert(bytes > 0 && !opus_encoder_ctl(encoder, OPUS_GET_FINAL_RANGE(&range)));
        word(bytes);
        word(range);
        assert(fwrite(packet, 1, bytes, stdout) == (size_t)bytes);
    }
    opus_encoder_destroy(encoder);
}

int main(int argc, char **argv) {
    if (argc == 2 && !strcmp(argv[1], "--active-filter")) {
        active_filter_rate_change();
        return ferror(stdout);
    }
    if (argc == 2 && !strcmp(argv[1],"--bandwidth-switch")) {
        bandwidth_switch();
        return ferror(stdout);
    }
    int varied = argc == 2 && !strcmp(argv[1],"--long-fec");
    int fec_reset = argc == 2 && !strcmp(argv[1],"--fec-reset");
    int fec = fec_reset || varied || (argc == 2 && !strcmp(argv[1],"--fec"));
    int reduced_dependency = fec_reset || (argc == 2 && !strcmp(argv[1],"--reduced-dependency"));
    int periodic = fec || reduced_dependency || (argc == 2 && !strcmp(argv[1],"--periodic"));
    if (argc != 1 && !periodic) return 2;
    for (int channels=1; channels<=2; channels++) for (int vbr=0; vbr<=1; vbr++) {
        for (int complexity=0; complexity<=10; complexity+=10) {
            int error;
            OpusEncoder *e=opus_encoder_create(16000,channels,OPUS_APPLICATION_AUDIO,&error);
            assert(e && !error && !opus_encoder_ctl(e,11002,1000));
            assert(!opus_encoder_ctl(e,OPUS_SET_BANDWIDTH(OPUS_BANDWIDTH_WIDEBAND)));
            assert(!opus_encoder_ctl(e,OPUS_SET_VBR(vbr)) && !opus_encoder_ctl(e,OPUS_SET_BITRATE(24000*channels)));
            assert(!opus_encoder_ctl(e,OPUS_SET_COMPLEXITY(complexity)));
            if (fec) {
                assert(!opus_encoder_ctl(e,OPUS_SET_INBAND_FEC(1)));
                assert(!opus_encoder_ctl(e,OPUS_SET_PACKET_LOSS_PERC(25)));
            }
            int state_bytes = opus_encoder_get_size(channels);
            OpusEncoder *copy = fec || reduced_dependency ? malloc(state_bytes) : NULL;
            assert(!(fec || reduced_dependency) || copy);
            uint32_t seed=42;
            int position=0;
            const int lengths[]={320,640,960,1280,1600,1920};
            for (int frame=0; frame<24; frame++) {
                if (reduced_dependency)
                    assert(!opus_encoder_ctl(e,OPUS_SET_PREDICTION_DISABLED(frame >= 8 && frame < 16)));
                const int samples=varied ? lengths[frame/4] : 320;
                opus_int16 pcm[3840]; unsigned char packet[1276]; opus_uint32 range;
                for (int i=0; i<channels*samples; i++) {
                    seed=1664525u*seed+1013904223u;
                    int noise=(int16_t)(seed>>16);
                    int time=position+i/channels;
                    pcm[i]=periodic ? 160*(time%109-54)+noise/12 : noise/2;
                }
                position+=samples;
                if (copy) memcpy(copy,e,state_bytes);
                int bytes=opus_encode(e,pcm,samples,packet,sizeof(packet));
                assert(bytes>0 && packet[0]<96 && !opus_encoder_ctl(e,OPUS_GET_FINAL_RANGE(&range)));
                if (copy) {
                    unsigned char duplicate[1276]; opus_uint32 copy_range;
                    assert(opus_encode(copy,pcm,samples,duplicate,sizeof(duplicate))==bytes);
                    assert(!memcmp(packet,duplicate,bytes));
                    assert(!opus_encoder_ctl(copy,OPUS_GET_FINAL_RANGE(&copy_range)) && range==copy_range);
                }
                word(bytes); word(range);
                assert(fwrite(packet,1,bytes,stdout)==(size_t)bytes);
            }
            free(copy);
            opus_encoder_destroy(e);
        }
    }
    return ferror(stdout);
}
