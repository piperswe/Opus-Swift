/* Golden values for the four standard CELT transform sizes in scalar libopus. */
#include "config.h"
#include "modes.h"
#include "opus_custom.h"
#include <stdint.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint32_t seed = 42;
static int sample(void) {
    seed = seed * UINT32_C(1664525) + UINT32_C(1013904223);
    return (int)(seed >> 12) - 524288;
}
static uint64_t mix(uint64_t h, celt_sig x) {
    uint32_t bits;
    memcpy(&bits,&x,sizeof(bits));
    return (h ^ bits) * UINT64_C(1099511628211);
}
int main(int argc, char **argv) {
    int err;
    if (argc!=1 && argc!=3) return 1;
    int rate=argc==3 ? atoi(argv[1]) : 48000;
    int frame=argc==3 ? atoi(argv[2]) : 960;
    const OpusCustomMode *mode = opus_custom_mode_create(rate, frame, &err);
    if (!mode || err) return 1;
    int overlap=mode->overlap;
    for (int shift=mode->maxLM; shift>=0; --shift) {
        const kiss_fft_state *fft = mode->mdct.kfft[shift];
        int n=fft->nfft;
        kiss_fft_cpx input[512], output[512];
        for (int i=0; i<n; ++i) { input[i].r=sample(); input[i].i=sample(); }
        for (int inverse=0; inverse<2; inverse++) {
            if (inverse) opus_ifft_c(fft,input,output); else opus_fft_c(fft,input,output);
            uint64_t hash=UINT64_C(14695981039346656037);
            for (int i=0; i<n; ++i) { hash=mix(hash,output[i].r); hash=mix(hash,output[i].i); }
            printf("%d %s %016" PRIx64 "\n", n, inverse?"ifft":"fft", hash);
        }
        celt_sig a[1920], b[1920];
        for (int i=0;i<2*n+overlap;i++) a[i]=sample();
        clt_mdct_forward_c(&mode->mdct,a,b,mode->window,overlap,shift,1,0);
        uint64_t hash=UINT64_C(14695981039346656037);
        for (int i=0;i<2*n;i++) hash=mix(hash,b[i]);
        printf("%d mdct %016" PRIx64 "\n",n*4,hash);
        for(int i=0;i<2*n;i++) a[i]=sample();
        for(int i=0;i<overlap/2;i++) b[i]=sample();
        clt_mdct_backward_c(&mode->mdct,a,b,mode->window,overlap,shift,1,0);
        hash=UINT64_C(14695981039346656037);
        for(int i=0;i<2*n+overlap/2;i++) hash=mix(hash,b[i]);
        printf("%d imdct %016" PRIx64 "\n",n*4,hash);
    }
#ifdef CUSTOM_MODES
    opus_custom_mode_destroy((OpusCustomMode *)mode);
#endif
    return 0;
}
