#include <stddef.h>
#include "opus.h"
#include "opus_multistream.h"
#include "opus_projection.h"
#include <stdarg.h>

extern int swift_opus_decoder_control(OpusDecoder *, int, int, opus_int32 *);

int opus_decoder_ctl(OpusDecoder *decoder, int request, ...) {
    va_list args;
    va_start(args, request);
    int value = 0;
    opus_int32 *out = NULL;
    opus_uint32 *range = NULL;
    opus_int32 range_bits;
    switch (request) {
        case OPUS_RESET_STATE: break;
        case OPUS_SET_GAIN_REQUEST:
        case OPUS_SET_COMPLEXITY_REQUEST:
        case OPUS_SET_PHASE_INVERSION_DISABLED_REQUEST:
            value = va_arg(args, int);
            break;
        case OPUS_GET_FINAL_RANGE_REQUEST:
            range = va_arg(args, opus_uint32 *);
            if (range) out = &range_bits;
            break;
        case OPUS_GET_GAIN_REQUEST:
        case OPUS_GET_COMPLEXITY_REQUEST:
        case OPUS_GET_BANDWIDTH_REQUEST:
        case OPUS_GET_SAMPLE_RATE_REQUEST:
        case OPUS_GET_PITCH_REQUEST:
        case OPUS_GET_LAST_PACKET_DURATION_REQUEST:
        case OPUS_GET_PHASE_INVERSION_DISABLED_REQUEST:
            out = va_arg(args, opus_int32 *);
            break;
        default:
            va_end(args);
            return OPUS_UNIMPLEMENTED;
    }
    va_end(args);
    int result = swift_opus_decoder_control(decoder, request, value, out);
    if (result == OPUS_OK && range) *range = (opus_uint32)range_bits;
    return result;
}

extern int swift_opus_encoder_control(OpusEncoder *, int, int, opus_int32 *);
int opus_encoder_ctl(OpusEncoder *encoder, int request, ...) {
    va_list args;
    va_start(args, request);
    int value = 0;
    opus_int32 *out = NULL, range_bits;
    opus_uint32 *range = NULL;
    switch (request) {
        case OPUS_RESET_STATE: break;
        case 11002: /* OPUS_SET_FORCE_MODE in the pinned reference */
        case OPUS_SET_DTX_REQUEST:
        case OPUS_SET_PREDICTION_DISABLED_REQUEST:
        case OPUS_SET_PHASE_INVERSION_DISABLED_REQUEST:
        case OPUS_SET_LSB_DEPTH_REQUEST:
        case OPUS_SET_EXPERT_FRAME_DURATION_REQUEST:
        case OPUS_SET_APPLICATION_REQUEST:
        case OPUS_SET_FORCE_CHANNELS_REQUEST:
        case OPUS_SET_MAX_BANDWIDTH_REQUEST:
        case OPUS_SET_BANDWIDTH_REQUEST:
        case OPUS_SET_COMPLEXITY_REQUEST:
        case OPUS_SET_SIGNAL_REQUEST:
        case OPUS_SET_PACKET_LOSS_PERC_REQUEST:
        case OPUS_SET_DRED_DURATION_REQUEST:
        case OPUS_SET_BITRATE_REQUEST:
        case OPUS_SET_INBAND_FEC_REQUEST:
        case OPUS_SET_VBR_CONSTRAINT_REQUEST:
        case OPUS_SET_VBR_REQUEST:
            value = va_arg(args, int);
            break;
        case OPUS_GET_FINAL_RANGE_REQUEST:
            range = va_arg(args, opus_uint32 *);
            if (range) out = &range_bits;
            break;
        case OPUS_GET_FORCE_CHANNELS_REQUEST:
        case OPUS_GET_MAX_BANDWIDTH_REQUEST:
        case OPUS_GET_BANDWIDTH_REQUEST:
        case OPUS_GET_COMPLEXITY_REQUEST:
        case OPUS_GET_SIGNAL_REQUEST:
        case OPUS_GET_DTX_REQUEST:
        case OPUS_GET_PREDICTION_DISABLED_REQUEST:
        case OPUS_GET_PHASE_INVERSION_DISABLED_REQUEST:
        case OPUS_GET_LSB_DEPTH_REQUEST:
        case OPUS_GET_EXPERT_FRAME_DURATION_REQUEST:
        case OPUS_GET_IN_DTX_REQUEST:
        case OPUS_GET_APPLICATION_REQUEST:
        case OPUS_GET_PACKET_LOSS_PERC_REQUEST:
        case OPUS_GET_DRED_DURATION_REQUEST:
        case OPUS_GET_BITRATE_REQUEST:
        case OPUS_GET_INBAND_FEC_REQUEST:
        case OPUS_GET_VBR_CONSTRAINT_REQUEST:
        case OPUS_GET_VBR_REQUEST:
        case OPUS_GET_LOOKAHEAD_REQUEST:
        case OPUS_GET_SAMPLE_RATE_REQUEST:
            out = va_arg(args, opus_int32 *);
            break;
        default:
            va_end(args);
            return OPUS_UNIMPLEMENTED;
    }
    va_end(args);
    int result = swift_opus_encoder_control(encoder, request, value, out);
    if (result == OPUS_OK && range) *range = (opus_uint32)range_bits;
    return result;
}

extern OpusDecoder *swift_opus_subdecoder(OpusMSDecoder *, int);
static int multistream_ctl(OpusMSDecoder *st, int request, va_list args) {
    OpusDecoder *first = swift_opus_subdecoder(st, 0);
    switch (request) {
        case OPUS_MULTISTREAM_GET_DECODER_STATE_REQUEST: {
            int index = va_arg(args, int);
            OpusDecoder **out = va_arg(args, OpusDecoder **);
            OpusDecoder *decoder = swift_opus_subdecoder(st, index);
            if (!out || !decoder) return OPUS_BAD_ARG;
            *out = decoder;
            return OPUS_OK;
        }
        case OPUS_GET_GAIN_REQUEST:
        case OPUS_GET_SAMPLE_RATE_REQUEST:
        case OPUS_GET_BANDWIDTH_REQUEST:
        case OPUS_GET_PHASE_INVERSION_DISABLED_REQUEST:
        case OPUS_GET_LAST_PACKET_DURATION_REQUEST:
            return opus_decoder_ctl(first, request, va_arg(args, opus_int32 *));
        case OPUS_GET_FINAL_RANGE_REQUEST: {
            opus_uint32 *range = va_arg(args, opus_uint32 *);
            if (!range) return OPUS_BAD_ARG;
            *range = 0;
            OpusDecoder *decoder;
            for (int i = 0; (decoder = swift_opus_subdecoder(st, i)); i++) {
                opus_uint32 next;
                int ret = opus_decoder_ctl(decoder, OPUS_GET_FINAL_RANGE(&next));
                if (ret) return ret;
                *range ^= next;
            }
            return OPUS_OK;
        }
        case OPUS_RESET_STATE:
        case OPUS_SET_GAIN_REQUEST:
        case OPUS_SET_PHASE_INVERSION_DISABLED_REQUEST: {
            int value = request == OPUS_RESET_STATE ? 0 : va_arg(args, int);
            OpusDecoder *decoder;
            for (int i = 0; (decoder = swift_opus_subdecoder(st, i)); i++) {
                int ret = opus_decoder_ctl(decoder, request, value);
                if (ret) return ret;
            }
            return OPUS_OK;
        }
        default: return OPUS_UNIMPLEMENTED;
    }
}

int opus_multistream_decoder_ctl(OpusMSDecoder *st, int request, ...) {
    va_list args;
    va_start(args, request);
    int result = multistream_ctl(st, request, args);
    va_end(args);
    return result;
}

extern OpusMSDecoder *swift_opus_projection_multistream(OpusProjectionDecoder *);
int opus_projection_decoder_ctl(OpusProjectionDecoder *st, int request, ...) {
    va_list args;
    va_start(args, request);
    int result = multistream_ctl(swift_opus_projection_multistream(st), request, args);
    va_end(args);
    return result;
}

extern OpusEncoder *swift_opus_subencoder(OpusMSEncoder *, int);
extern int swift_opus_ms_encoder_control(OpusMSEncoder *, int, int, opus_int32 *);
extern int swift_opus_projection_matrix(OpusProjectionEncoder *, int, opus_int32 *, unsigned char *, int);

static int multistream_encoder_ctl(OpusMSEncoder *st, int request, va_list args) {
    switch (request) {
        case OPUS_MULTISTREAM_GET_ENCODER_STATE_REQUEST: {
            int index = va_arg(args, int);
            OpusEncoder **out = va_arg(args, OpusEncoder **);
            OpusEncoder *enc = swift_opus_subencoder(st, index);
            if (!out || !enc) return OPUS_BAD_ARG;
            *out = enc;
            return OPUS_OK;
        }
        case OPUS_RESET_STATE:
            return swift_opus_ms_encoder_control(st, request, 0, NULL);
        case OPUS_SET_BITRATE_REQUEST:
            return swift_opus_ms_encoder_control(st, request, va_arg(args, int), NULL);
        case OPUS_GET_BITRATE_REQUEST:
            return swift_opus_ms_encoder_control(st, request, 0, va_arg(args, opus_int32 *));
        case OPUS_GET_FINAL_RANGE_REQUEST: {
            opus_uint32 *out = va_arg(args, opus_uint32 *);
            if (!out) return OPUS_BAD_ARG;
            opus_int32 range;
            int result = swift_opus_ms_encoder_control(st, request, 0, &range);
            if (!result) *out = (opus_uint32)range;
            return result;
        }
        case 11002:
        case OPUS_SET_VBR_REQUEST:
        case OPUS_SET_VBR_CONSTRAINT_REQUEST:
        case OPUS_SET_MAX_BANDWIDTH_REQUEST:
        case OPUS_SET_BANDWIDTH_REQUEST:
        case OPUS_SET_SIGNAL_REQUEST:
        case OPUS_SET_APPLICATION_REQUEST:
        case OPUS_SET_INBAND_FEC_REQUEST:
        case OPUS_SET_PACKET_LOSS_PERC_REQUEST:
        case OPUS_SET_DTX_REQUEST:
        case OPUS_SET_FORCE_CHANNELS_REQUEST:
        case OPUS_SET_LSB_DEPTH_REQUEST:
        case OPUS_SET_COMPLEXITY_REQUEST:
        case OPUS_SET_PREDICTION_DISABLED_REQUEST:
        case OPUS_SET_PHASE_INVERSION_DISABLED_REQUEST: {
            int value = va_arg(args, int);
            OpusEncoder *encoder;
            for (int i=0; (encoder=swift_opus_subencoder(st, i)); i++) {
                int result = opus_encoder_ctl(encoder, request, value);
                if (result != OPUS_OK) return result;
            }
            return OPUS_OK;
        }
        case OPUS_GET_LSB_DEPTH_REQUEST:
        case OPUS_GET_BANDWIDTH_REQUEST:
        case OPUS_GET_COMPLEXITY_REQUEST:
        case OPUS_GET_PACKET_LOSS_PERC_REQUEST:
        case OPUS_GET_DTX_REQUEST:
        case OPUS_GET_VBR_CONSTRAINT_REQUEST:
        case OPUS_GET_SIGNAL_REQUEST:
        case OPUS_GET_INBAND_FEC_REQUEST:
        case OPUS_GET_FORCE_CHANNELS_REQUEST:
        case OPUS_GET_PREDICTION_DISABLED_REQUEST:
        case OPUS_GET_PHASE_INVERSION_DISABLED_REQUEST:
        case OPUS_GET_APPLICATION_REQUEST:
        case OPUS_GET_VBR_REQUEST:
        case OPUS_GET_LOOKAHEAD_REQUEST:
        case OPUS_GET_SAMPLE_RATE_REQUEST:
            return opus_encoder_ctl(swift_opus_subencoder(st, 0), request, va_arg(args, opus_int32 *));
        default: return OPUS_UNIMPLEMENTED;
    }
}

int opus_multistream_encoder_ctl(OpusMSEncoder *st, int request, ...) {
    va_list args;
    va_start(args, request);
    int result = multistream_encoder_ctl(st, request, args);
    va_end(args);
    return result;
}

int opus_projection_encoder_ctl(OpusProjectionEncoder *st, int request, ...) {
    va_list args;
    va_start(args, request);
    int result;
    switch (request) {
        case OPUS_PROJECTION_GET_DEMIXING_MATRIX_GAIN_REQUEST:
        case OPUS_PROJECTION_GET_DEMIXING_MATRIX_SIZE_REQUEST:
            result = swift_opus_projection_matrix(st, request, va_arg(args, opus_int32 *), NULL, 0);
            break;
        case OPUS_PROJECTION_GET_DEMIXING_MATRIX_REQUEST: {
            unsigned char *matrix = va_arg(args, unsigned char *);
            int size = va_arg(args, opus_int32);
            result = swift_opus_projection_matrix(st, request, NULL, matrix, size);
            break;
        }
        default: result = multistream_encoder_ctl((OpusMSEncoder *)st, request, args);
    }
    va_end(args);
    return result;
}

/* The release only defines a variadic DRED control with USE_WEIGHTS_FILE.
   This package ships its model in the SwiftPM product. */
int opus_dred_decoder_ctl(OpusDREDDecoder *st, int request, ...) {
    (void)st;
    (void)request;
    return OPUS_UNIMPLEMENTED;
}

#include "opus_custom.h"
extern int swift_opus_custom_control(void *, int, int, int, opus_int32 *);
static int custom_ctl(void *st, int encoder, int request, va_list args) {
    switch (request) {
        case OPUS_RESET_STATE: return swift_opus_custom_control(st,encoder,request,0,NULL);
        case OPUS_SET_BITRATE_REQUEST:
        case OPUS_SET_VBR_REQUEST:
        case OPUS_SET_VBR_CONSTRAINT_REQUEST:
        case OPUS_SET_PACKET_LOSS_PERC_REQUEST:
        case OPUS_SET_LSB_DEPTH_REQUEST:
            if (!encoder) return OPUS_UNIMPLEMENTED;
            return swift_opus_custom_control(st,encoder,request,va_arg(args,int),NULL);
        case OPUS_SET_PHASE_INVERSION_DISABLED_REQUEST:
        case OPUS_SET_COMPLEXITY_REQUEST:
            return swift_opus_custom_control(st,encoder,request,va_arg(args,int),NULL);
        case OPUS_GET_FINAL_RANGE_REQUEST: {
            opus_uint32 *out = va_arg(args,opus_uint32 *);
            opus_int32 value;
            if (!out) return OPUS_BAD_ARG;
            int result = swift_opus_custom_control(st,encoder,request,0,&value);
            if (!result) *out = (opus_uint32)value;
            return result;
        }
        case OPUS_GET_LOOKAHEAD_REQUEST:
        case OPUS_GET_COMPLEXITY_REQUEST:
        case OPUS_GET_PITCH_REQUEST:
            if (encoder) return OPUS_UNIMPLEMENTED;
            break;
        case OPUS_GET_LSB_DEPTH_REQUEST:
            if (!encoder) return OPUS_UNIMPLEMENTED;
            break;
        case OPUS_GET_PHASE_INVERSION_DISABLED_REQUEST: break;
        default: return OPUS_UNIMPLEMENTED;
    }
    opus_int32 *out = va_arg(args,opus_int32 *);
    return out ? swift_opus_custom_control(st,encoder,request,0,out) : OPUS_BAD_ARG;
}
int opus_custom_encoder_ctl(OpusCustomEncoder *st,int request,...) {
    va_list args;
    va_start(args,request);
    int result = custom_ctl(st,1,request,args);
    va_end(args);
    return result;
}
int opus_custom_decoder_ctl(OpusCustomDecoder *st,int request,...) {
    va_list args;
    va_start(args,request);
    int result = custom_ctl(st,0,request,args);
    va_end(args);
    return result;
}
