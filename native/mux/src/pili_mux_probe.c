#include "pili_mux_internal.h"

#include <stdarg.h>
#include <stdio.h>
#include <string.h>

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>
#include <libavutil/error.h>
#include <libavutil/log.h>

void pili_set_errbuf(char *buf, int32_t size, const char *fmt, ...)
{
    va_list ap;
    if (!buf || size <= 0)
        return;
    va_start(ap, fmt);
    vsnprintf(buf, (size_t)size, fmt, ap);
    va_end(ap);
    buf[size - 1] = '\0';
}

const char *pili_codec_name(int codec_id)
{
    switch (codec_id) {
    case AV_CODEC_ID_H264: return "h264";
    case AV_CODEC_ID_HEVC: return "hevc";
    case AV_CODEC_ID_AV1: return "av1";
    case AV_CODEC_ID_VP9: return "vp9";
    case AV_CODEC_ID_VP8: return "vp8";
    case AV_CODEC_ID_MPEG4: return "mpeg4";
    case AV_CODEC_ID_MPEG2VIDEO: return "mpeg2video";
    case AV_CODEC_ID_AAC: return "aac";
    case AV_CODEC_ID_EAC3: return "eac3";
    case AV_CODEC_ID_AC3: return "ac3";
    case AV_CODEC_ID_FLAC: return "flac";
    case AV_CODEC_ID_MP3: return "mp3";
    case AV_CODEC_ID_OPUS: return "opus";
    case AV_CODEC_ID_VORBIS: return "vorbis";
    case AV_CODEC_ID_ALAC: return "alac";
    case AV_CODEC_ID_PCM_S16LE: return "pcm_s16le";
    case AV_CODEC_ID_PCM_S16BE: return "pcm_s16be";
    case AV_CODEC_ID_PCM_S24LE: return "pcm_s24le";
    case AV_CODEC_ID_PCM_S24BE: return "pcm_s24be";
    case AV_CODEC_ID_PCM_F32LE: return "pcm_f32le";
    case AV_CODEC_ID_PCM_F32BE: return "pcm_f32be";
    case AV_CODEC_ID_PCM_S32LE: return "pcm_s32le";
    case AV_CODEC_ID_DTS: return "dts";
    case AV_CODEC_ID_TRUEHD: return "truehd";
    default: return "unknown";
    }
}

PILI_MUX_API const char *pili_mux_version(void)
{
    return av_version_info();
}

static int has_token(const char *list, const char *name)
{
    size_t n = strlen(name);
    const char *p = list;
    while (*p) {
        const char *e = strchr(p, ',');
        size_t len = e ? (size_t)(e - p) : strlen(p);
        if (len == n && memcmp(p, name, n) == 0)
            return 1;
        if (!e)
            break;
        p = e + 1;
    }
    return 0;
}

static void append_codec(char *buf, size_t cap, const char *name)
{
    size_t len;
    if (!name || !*name || cap == 0 || has_token(buf, name))
        return;
    len = strlen(buf);
    if (len >= cap - 1)
        return;
    if (len > 0) {
        if (len + 1 >= cap - 1)
            return;
        buf[len++] = ',';
        buf[len] = '\0';
    }
    snprintf(buf + len, cap - len, "%s", name);
}

int64_t pili_input_duration_us(void *opaque)
{
    AVFormatContext *ic = (AVFormatContext *)opaque;
    int64_t best = 0;
    unsigned int i;
    if (!ic)
        return 0;
    if (ic->duration != AV_NOPTS_VALUE && ic->duration > 0)
        return ic->duration;
    for (i = 0; i < ic->nb_streams; i++) {
        AVStream *st = ic->streams[i];
        if (st->duration != AV_NOPTS_VALUE && st->duration > 0) {
            int64_t d = av_rescale_q(st->duration, st->time_base, AV_TIME_BASE_Q);
            if (d > best)
                best = d;
        }
    }
    return best;
}

int64_t pili_input_start_us(void *opaque)
{
    AVFormatContext *ic = (AVFormatContext *)opaque;
    int64_t best = AV_NOPTS_VALUE;
    unsigned int i;
    if (!ic)
        return 0;
    if (ic->start_time != AV_NOPTS_VALUE)
        return ic->start_time;
    for (i = 0; i < ic->nb_streams; i++) {
        AVStream *st = ic->streams[i];
        if (st->start_time != AV_NOPTS_VALUE) {
            int64_t t = av_rescale_q(st->start_time, st->time_base, AV_TIME_BASE_Q);
            if (best == AV_NOPTS_VALUE || t < best)
                best = t;
        }
    }
    return best == AV_NOPTS_VALUE ? 0 : best;
}

int32_t pili_probe_impl(const char *path, pili_mux_probe_result *out,
                        char *errbuf, int32_t errbuf_size)
{
    AVFormatContext *ic = NULL;
    unsigned int i;
    int ret;
    int64_t dur;

    if (errbuf && errbuf_size > 0)
        errbuf[0] = '\0';
    if (getenv("PILI_MUX_DEBUG"))
        av_log_set_level(AV_LOG_DEBUG);
    else
        av_log_set_level(AV_LOG_QUIET);
    if (!path || !*path || !out) {
        pili_set_errbuf(errbuf, errbuf_size, "invalid probe arguments");
        return PILI_MUX_ERR_INVALID_ARG;
    }
    memset(out, 0, sizeof(*out));
    out->duration_us = -1;

    ret = avformat_open_input(&ic, path, NULL, NULL);
    if (ret < 0) {
        char eb[AV_ERROR_MAX_STRING_SIZE];
        av_strerror(ret, eb, sizeof(eb));
        pili_set_errbuf(errbuf, errbuf_size, "cannot open media '%s': %s", path, eb);
        return PILI_MUX_ERR_INPUT_OPEN;
    }

    ret = avformat_find_stream_info(ic, NULL);
    if (ret < 0 && ic->nb_streams == 0) {
        char eb[AV_ERROR_MAX_STRING_SIZE];
        av_strerror(ret, eb, sizeof(eb));
        pili_set_errbuf(errbuf, errbuf_size, "cannot read media info for '%s': %s", path, eb);
        avformat_close_input(&ic);
        return PILI_MUX_ERR_INPUT_OPEN;
    }

    for (i = 0; i < ic->nb_streams; i++) {
        AVStream *st = ic->streams[i];
        AVCodecParameters *par = st->codecpar;
        if (!par)
            continue;
        if (par->codec_type == AVMEDIA_TYPE_VIDEO &&
            !(st->disposition & AV_DISPOSITION_ATTACHED_PIC)) {
            out->has_video = 1;
            append_codec(out->video_codecs, sizeof(out->video_codecs),
                         pili_codec_name(par->codec_id));
        } else if (par->codec_type == AVMEDIA_TYPE_AUDIO) {
            out->has_audio = 1;
            append_codec(out->audio_codecs, sizeof(out->audio_codecs),
                         pili_codec_name(par->codec_id));
        }
    }

    dur = pili_input_duration_us(ic);
    if (dur > 0)
        out->duration_us = dur;

    avformat_close_input(&ic);
    return PILI_MUX_OK;
}

PILI_MUX_API int32_t pili_mux_probe(const char *path, pili_mux_probe_result *out,
                       char *errbuf, int32_t errbuf_size)
{
    return pili_probe_impl(path, out, errbuf, errbuf_size);
}
