/* Golden values for the four standard CELT transform sizes in scalar libopus. */
#include "config.h"
#include "modes.h"
#include "opus_custom.h"
#include <stdint.h>
#include <inttypes.h>
#include <stdio.h>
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
int main(void) {
    int err;
    const OpusCustomMode *mode = opus_custom_mode_create(48000, 960, &err);
    if (!mode || err) return 1;
    for (int shift=3; shift>=0; --shift) {
        const kiss_fft_state *fft = mode->mdct.kfft[shift];
        int n=fft->nfft;
        kiss_fft_cpx input[480], output[480];
        for (int i=0; i<n; ++i) { input[i].r=sample(); input[i].i=sample(); }
        for (int inverse=0; inverse<2; inverse++) {
            if (inverse) opus_ifft_c(fft,input,output); else opus_fft_c(fft,input,output);
            uint64_t hash=UINT64_C(14695981039346656037);
            for (int i=0; i<n; ++i) { hash=mix(hash,output[i].r); hash=mix(hash,output[i].i); }
            printf("%d %s %016" PRIx64 "\n", n, inverse?"ifft":"fft", hash);
        }
        celt_sig a[1920], b[1920];
        for (int i=0;i<2*n+120;i++) a[i]=sample();
        clt_mdct_forward_c(&mode->mdct,a,b,mode->window,120,shift,1,0);
        uint64_t hash=UINT64_C(14695981039346656037);
        for (int i=0;i<2*n;i++) hash=mix(hash,b[i]);
        printf("%d mdct %016" PRIx64 "\n",n*4,hash);
        for(int i=0;i<2*n;i++) a[i]=sample();
        for(int i=0;i<60;i++) b[i]=sample();
        clt_mdct_backward_c(&mode->mdct,a,b,mode->window,120,shift,1,0);
        hash=UINT64_C(14695981039346656037);
        for(int i=0;i<2*n+60;i++) hash=mix(hash,b[i]);
        printf("%d imdct %016" PRIx64 "\n",n*4,hash);
    }
#ifdef CUSTOM_MODES
    opus_custom_mode_destroy((OpusCustomMode *)mode);
#endif
    return 0;
}
