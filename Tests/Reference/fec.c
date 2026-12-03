/* Generate voiced 16-kHz speech-like input and retain an LBRR-bearing packet
   together with its two predecessors and the C decoder's recovered PCM. */
#include "opus.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int record(FILE *out, unsigned char *packet, int size, uint32_t range) {
    unsigned char header[8];
    for (int i = 0; i < 4; i++) {
        header[i] = (unsigned)size >> (24 - i*8);
        header[i+4] = range >> (24 - i*8);
    }
    return fwrite(header, 1, 8, out) == 8 && fwrite(packet, 1, size, out) == (size_t)size;
}

int main(int argc, char **argv) {
    if (argc != 3) return 2;
    int status;
    OpusEncoder *encoder = opus_encoder_create(16000, 1, OPUS_APPLICATION_VOIP, &status);
    OpusDecoder *decoder = opus_decoder_create(16000, 1, &status);
    if (!encoder || !decoder || opus_encoder_ctl(encoder, OPUS_SET_BITRATE(24000)) ||
        opus_encoder_ctl(encoder, OPUS_SET_INBAND_FEC(1)) ||
        opus_encoder_ctl(encoder, OPUS_SET_PACKET_LOSS_PERC(25)) ||
        opus_encoder_ctl(encoder, OPUS_SET_SIGNAL(OPUS_SIGNAL_VOICE))) return 1;
    FILE *bits = fopen(argv[1], "wb"), *audio = fopen(argv[2], "wb");
    if (!bits || !audio) return 1;
    unsigned char packets[3][1276];
    int sizes[3];
    opus_uint32 ranges[3];
    opus_int16 pcm[320];
    for (int frame = 0; frame < 60; frame++) {
        for (int i = 0; i < 320; i++) {
            int sample = frame*320+i;
            pcm[i] = ((sample%107)-53)*240 + ((sample%53)-26)*145;
        }
        int current = frame%3;
        sizes[current] = opus_encode(encoder, pcm, 320, packets[current], 1276);
        if (sizes[current] <= 0 || opus_encoder_ctl(encoder, OPUS_GET_FINAL_RANGE(&ranges[current]))) return 1;
        if (frame >= 2 && opus_packet_has_lbrr(packets[current], sizes[current]) == 1) {
            for (int i = 0; i < 3; i++) {
                int index = (frame-2+i)%3;
                if (!record(bits, packets[index], sizes[index], ranges[index])) return 1;
                if (i == 1) continue; /* Simulate loss of the middle packet. */
                if (opus_decode(decoder, packets[index], sizes[index], pcm, 320, i == 2) != 320) return 1;
            }
            for (int i = 0; i < 320; i++) {
                uint16_t sample = (uint16_t)pcm[i];
                if (fputc(sample & 255, audio) == EOF || fputc(sample >> 8, audio) == EOF) return 1;
            }
            opus_decoder_destroy(decoder);
            opus_encoder_destroy(encoder);
            return fclose(bits) || fclose(audio);
        }
    }
    return 1;
}
