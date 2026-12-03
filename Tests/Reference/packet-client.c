/* This client links independently against each implementation.
   stdout is a transcript for byte-for-byte comparison. */
#include "opus.h"
#include "opus_multistream.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void word(int32_t value) {
    uint32_t bits = (uint32_t)value;
    for (int s = 24; s >= 0; s -= 8) if (putchar((bits >> s) & 255) == EOF) exit(1);
}

static void packet(const unsigned char *bytes, int size) {
    const unsigned char *frames[48];
    opus_int16 lengths[48];
    unsigned char toc;
    int offset;
    int count = opus_packet_parse(bytes, size, &toc, frames, lengths, &offset);
    word(count);
    word(opus_packet_get_nb_frames(bytes, size));
    word(opus_packet_get_bandwidth(bytes));
    word(opus_packet_get_nb_channels(bytes));
    for (int rate = 8000; rate <= 48000; rate += 4000)
        word(opus_packet_get_nb_samples(bytes, size, rate));
    if (count < 1) return;
    word(toc);
    word(offset);
    for (int i = 0; i < count; i++) {
        word((int)(frames[i] - bytes));
        word(lengths[i]);
    }
    OpusRepacketizer *rp = malloc(opus_repacketizer_get_size());
    if (!rp || opus_repacketizer_init(rp) != rp || opus_repacketizer_cat(rp, bytes, size)) exit(1);
    word(opus_repacketizer_get_nb_frames(rp));
    unsigned char output[4096];
    int used = opus_repacketizer_out(rp, output, sizeof(output));
    word(used);
    if (used > 0) fwrite(output, 1, used, stdout);
    for (int i = 0; i < count; i++) {
        used = opus_repacketizer_out_range(rp, i, i+1, output, sizeof(output));
        word(used);
        if (used > 0) fwrite(output, 1, used, stdout);
    }
    free(rp);
    if (size + 259 >= (int)sizeof(output)) return;
    memcpy(output, bytes, size);
    int padded = opus_packet_pad(output, size, size + 259);
    word(padded);
    if (padded == 0) {
        fwrite(output, 1, size + 259, stdout);
        used = opus_packet_unpad(output, size + 259);
        word(used);
        if (used > 0) fwrite(output, 1, used, stdout);
    }
}

int main(void) {
    unsigned char data[1500];
    for (int toc = 0; toc < 256; toc++) {
        for (int length = 1; length <= 16; length++) {
            for (int flags = 0; flags < 4; flags++) {
                memset(data, 1, sizeof(data));
                data[0] = (unsigned char)toc;
                data[1] = (unsigned char)((flags << 6) | 3);
                packet(data, length);
            }
        }
    }
    unsigned char record[8];
    while (fread(record, 1, 8, stdin) == 8) {
        uint32_t length = 0;
        for (int i = 0; i < 4; i++) length = (length << 8) | record[i];
        if (!length || length > sizeof(data) || fread(data, 1, length, stdin) != length) return 1;
        packet(data, (int)length);
    }
    float memory[2] = {0};
    for (int frame = 0; frame < 100; frame++) {
        float samples[240];
        for (int i = 0; i < 240; i++) samples[i] = ((i*13 + frame) % 97 - 48) / 19.0f;
        opus_pcm_soft_clip(samples, 120, 2, memory);
        fwrite(samples, sizeof(float), 240, stdout);
        fwrite(memory, sizeof(float), 2, stdout);
    }
    return ferror(stdin) || ferror(stdout);
}
