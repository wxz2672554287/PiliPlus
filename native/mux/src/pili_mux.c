#include "pili_mux_internal.h"

#include <errno.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <process.h>
#include <windows.h>
#include <sys/stat.h>
#else
#include <pthread.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavformat/avio.h>
#include <libavutil/avutil.h>
#include <libavutil/dict.h>
#include <libavutil/error.h>
#include <libavutil/mathematics.h>
#include <libavutil/log.h>
#include <libavutil/mem.h>

#define PILI_MUX_MAX_INPUTS 8
#define PILI_MUX_ERRMSG_MAX 1024

struct pili_mux_handle {
    char *inputs[PILI_MUX_MAX_INPUTS];
    int input_count;
    char *output;
    char *container;
    _Atomic int32_t *cancel_flag;
    _Atomic int status;
    _Atomic int64_t written;
    _Atomic int64_t total;
    _Atomic int cancel_requested;
    int32_t err_code;
    char err_msg[PILI_MUX_ERRMSG_MAX];
    int thread_started;
#ifdef _WIN32
    HANDLE thread;
#else
    pthread_t thread;
#endif
};

typedef struct MuxInput {
    AVFormatContext *fmt;
    int64_t size;
    int used;
} MuxInput;

typedef struct MuxStream {
    int in_idx;
    int in_stream_idx;
    int out_idx;
    AVRational tb;
    AVPacket *pending;
    int eof;
    int64_t last_mux_dts;
    int64_t ts_rescale_delta_last;
    int derive_dts_delay; /* Matroska video -> MP4: let muxer derive DTS */
} MuxStream;

static void init_logging(void)
{
    const char *dbg = getenv("PILI_MUX_DEBUG");
    if (dbg && strcmp(dbg, "trace") == 0)
        av_log_set_level(AV_LOG_TRACE);
    else if (dbg)
        av_log_set_level(AV_LOG_DEBUG);
    else
        av_log_set_level(AV_LOG_QUIET);
}

static void set_error(pili_mux_handle *h, int32_t code, const char *fmt, ...)
{
    va_list ap;
    if (!h)
        return;
    h->err_code = code;
    va_start(ap, fmt);
    vsnprintf(h->err_msg, sizeof(h->err_msg), fmt, ap);
    va_end(ap);
    h->err_msg[sizeof(h->err_msg) - 1] = '\0';
}

static char *dup_cstr(const char *s)
{
    size_t n;
    char *p;
    if (!s)
        return NULL;
    n = strlen(s) + 1;
    p = (char *)malloc(n);
    if (p)
        memcpy(p, s, n);
    return p;
}

#ifdef _WIN32
/* FFmpeg treats Windows paths as UTF-8; convert to UTF-16 for CRT calls so
 * non-ASCII user names (e.g. C:\\Users\\<中文>) work for stat/remove. */
static wchar_t *utf8_to_wide(const char *s)
{
    int n;
    wchar_t *w;
    if (!s)
        return NULL;
    n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0);
    if (n <= 0)
        return NULL;
    w = (wchar_t *)malloc((size_t)n * sizeof(wchar_t));
    if (!w)
        return NULL;
    if (!MultiByteToWideChar(CP_UTF8, 0, s, -1, w, n)) {
        free(w);
        return NULL;
    }
    return w;
}
#endif

static int64_t file_size_64(const char *path)
{
    if (!path)
        return -1;
#ifdef _WIN32
    {
        struct _stat64 st;
        wchar_t *w = utf8_to_wide(path);
        int ok;
        if (!w)
            return -1;
        ok = (_wstat64(w, &st) == 0 && st.st_size > 0);
        free(w);
        if (ok)
            return (int64_t)st.st_size;
    }
#else
    {
        struct stat st;
        if (stat(path, &st) == 0 && st.st_size > 0)
            return (int64_t)st.st_size;
    }
#endif
    return -1;
}

static void remove_output_file(const char *path)
{
#ifdef _WIN32
    wchar_t *w = utf8_to_wide(path);
    if (w) {
        _wremove(w);
        free(w);
    }
#else
    remove(path);
#endif
}

static int same_path(const char *a, const char *b)
{
#ifdef _WIN32
    return _stricmp(a, b) == 0;
#else
    return strcmp(a, b) == 0;
#endif
}

PILI_MUX_API void pili_mux_set_cancel_flag(int32_t *flag, int32_t value)
{
    if (flag)
        atomic_store_explicit((_Atomic int32_t *)flag, value, memory_order_relaxed);
}

static int is_canceled(pili_mux_handle *h)
{
    if (atomic_load_explicit(&h->cancel_requested, memory_order_relaxed))
        return 1;
    if (h->cancel_flag &&
        atomic_load_explicit(h->cancel_flag, memory_order_relaxed))
        return 1;
    return 0;
}

PILI_MUX_API pili_mux_handle *pili_mux_create(const char *const *inputs, int32_t input_count,
    const char *output_path, const char *container, int32_t *cancel_flag,
    char *errbuf, int32_t errbuf_size)
{
    pili_mux_handle *h = NULL;
    int i;

    if (errbuf && errbuf_size > 0)
        errbuf[0] = '\0';
    init_logging();
    if (!inputs || input_count < 1 || input_count > PILI_MUX_MAX_INPUTS ||
        !output_path || !*output_path || !container || !*container) {
        pili_set_errbuf(errbuf, errbuf_size, "invalid mux arguments");
        return NULL;
    }
    for (i = 0; i < input_count; i++) {
        if (!inputs[i] || !*inputs[i]) {
            pili_set_errbuf(errbuf, errbuf_size, "empty input path at index %d", i);
            return NULL;
        }
        if (same_path(inputs[i], output_path)) {
            pili_set_errbuf(errbuf, errbuf_size,
                            "output path must not equal an input path");
            return NULL;
        }
    }

    h = (pili_mux_handle *)calloc(1, sizeof(*h));
    if (!h) {
        pili_set_errbuf(errbuf, errbuf_size, "out of memory");
        return NULL;
    }
    h->input_count = input_count;
    h->output = dup_cstr(output_path);
    h->container = dup_cstr(container);
    if (!h->output || !h->container) {
        pili_set_errbuf(errbuf, errbuf_size, "out of memory");
        goto bad;
    }
    for (i = 0; i < input_count; i++) {
        h->inputs[i] = dup_cstr(inputs[i]);
        if (!h->inputs[i]) {
            pili_set_errbuf(errbuf, errbuf_size, "out of memory");
            goto bad;
        }
    }
    /* Normalize container name to lower case. */
    for (i = 0; h->container[i]; i++) {
        if (h->container[i] >= 'A' && h->container[i] <= 'Z')
            h->container[i] = (char)(h->container[i] - 'A' + 'a');
    }
    h->cancel_flag = (_Atomic int32_t *)cancel_flag;
    atomic_init(&h->status, PILI_MUX_STATUS_RUNNING);
    atomic_init(&h->written, 0);
    atomic_init(&h->total, 0);
    atomic_init(&h->cancel_requested, 0);
    return h;

bad:
    if (h) {
        for (i = 0; i < PILI_MUX_MAX_INPUTS; i++)
            free(h->inputs[i]);
        free(h->output);
        free(h->container);
        free(h);
    }
    return NULL;
}

static int codec_allowed_mp4_video(enum AVCodecID id)
{
    return id == AV_CODEC_ID_H264 || id == AV_CODEC_ID_HEVC ||
           id == AV_CODEC_ID_AV1 || id == AV_CODEC_ID_VP9;
}

static int codec_allowed_mp4_audio(enum AVCodecID id)
{
    return id == AV_CODEC_ID_AAC || id == AV_CODEC_ID_EAC3 ||
           id == AV_CODEC_ID_AC3 || id == AV_CODEC_ID_ALAC ||
           id == AV_CODEC_ID_MP3;
}

static int codec_allowed_mkv_video(enum AVCodecID id)
{
    return codec_allowed_mp4_video(id) || id == AV_CODEC_ID_VP8 ||
           id == AV_CODEC_ID_MPEG4 || id == AV_CODEC_ID_MPEG2VIDEO;
}

static int codec_allowed_mkv_audio(enum AVCodecID id)
{
    return codec_allowed_mp4_audio(id) || id == AV_CODEC_ID_FLAC ||
           id == AV_CODEC_ID_OPUS || id == AV_CODEC_ID_VORBIS ||
           id == AV_CODEC_ID_DTS || id == AV_CODEC_ID_TRUEHD ||
           id == AV_CODEC_ID_PCM_S16LE || id == AV_CODEC_ID_PCM_S24LE ||
           id == AV_CODEC_ID_PCM_S32LE || id == AV_CODEC_ID_PCM_F32LE;
}

static int32_t select_muxer(pili_mux_handle *h, int has_v, enum AVCodecID vc,
                            int has_a, enum AVCodecID ac, const char **muxer_out)
{
    const char *c = h->container;
    const char *vn = pili_codec_name(vc);
    const char *an = pili_codec_name(ac);

    if (!has_v && !has_a) {
        set_error(h, PILI_MUX_ERR_NO_STREAM, "no audio or video stream found");
        return PILI_MUX_ERR_NO_STREAM;
    }

    if (strcmp(c, "mp4") == 0) {
        if (has_v && !codec_allowed_mp4_video(vc)) {
            set_error(h, PILI_MUX_ERR_UNSUPPORTED_CODEC,
                      "mp4 does not support video codec '%s'", vn);
            return PILI_MUX_ERR_UNSUPPORTED_CODEC;
        }
        if (has_a && !codec_allowed_mp4_audio(ac)) {
            if (ac == AV_CODEC_ID_FLAC) {
                set_error(h, PILI_MUX_ERR_UNSUPPORTED_CODEC,
                          "mp4 cannot store flac audio as Bilibili expects; use mkv for flac audio or flac for audio-only");
            } else {
                set_error(h, PILI_MUX_ERR_UNSUPPORTED_CODEC,
                          "mp4 does not support audio codec '%s'", an);
            }
            return PILI_MUX_ERR_UNSUPPORTED_CODEC;
        }
        *muxer_out = "mp4";
        return PILI_MUX_OK;
    }
    if (strcmp(c, "m4a") == 0) {
        if (!has_a) {
            set_error(h, PILI_MUX_ERR_CONTAINER, "m4a output requires an audio stream");
            return PILI_MUX_ERR_CONTAINER;
        }
        if (has_v) {
            set_error(h, PILI_MUX_ERR_CONTAINER, "m4a output is audio-only; use mp4 for video");
            return PILI_MUX_ERR_CONTAINER;
        }
        if (!codec_allowed_mp4_audio(ac)) {
            set_error(h, PILI_MUX_ERR_UNSUPPORTED_CODEC,
                      "m4a does not support audio codec '%s' (use flac or mkv)", an);
            return PILI_MUX_ERR_UNSUPPORTED_CODEC;
        }
        *muxer_out = "ipod";
        return PILI_MUX_OK;
    }
    if (strcmp(c, "mkv") == 0) {
        if (has_v && !codec_allowed_mkv_video(vc)) {
            set_error(h, PILI_MUX_ERR_UNSUPPORTED_CODEC,
                      "mkv does not support video codec '%s' in this build", vn);
            return PILI_MUX_ERR_UNSUPPORTED_CODEC;
        }
        if (has_a && !codec_allowed_mkv_audio(ac)) {
            set_error(h, PILI_MUX_ERR_UNSUPPORTED_CODEC,
                      "mkv does not support audio codec '%s' in this build", an);
            return PILI_MUX_ERR_UNSUPPORTED_CODEC;
        }
        *muxer_out = "matroska";
        return PILI_MUX_OK;
    }
    if (strcmp(c, "flac") == 0) {
        if (has_v) {
            set_error(h, PILI_MUX_ERR_CONTAINER,
                      "flac output is audio-only and cannot contain video");
            return PILI_MUX_ERR_CONTAINER;
        }
        if (!has_a || ac != AV_CODEC_ID_FLAC) {
            set_error(h, PILI_MUX_ERR_UNSUPPORTED_CODEC,
                      "flac output requires flac audio (got '%s')", an);
            return PILI_MUX_ERR_UNSUPPORTED_CODEC;
        }
        *muxer_out = "flac";
        return PILI_MUX_OK;
    }

    set_error(h, PILI_MUX_ERR_CONTAINER,
              "unsupported container '%s' (expected mp4, mkv, m4a or flac)", c);
    return PILI_MUX_ERR_CONTAINER;
}

static void update_progress(pili_mux_handle *h, AVFormatContext *oc)
{
    int64_t pos;
    if (!oc || !oc->pb)
        return;
    pos = avio_tell(oc->pb);
    if (pos >= 0)
        atomic_store_explicit(&h->written, pos, memory_order_relaxed);
}

static void shift_packet(AVPacket *pkt, AVRational tb, int64_t origin_us)
{
    int64_t ticks;
    if (origin_us == 0)
        return;
    ticks = av_rescale_q(origin_us, (AVRational){1, AV_TIME_BASE}, tb);
    if (pkt->pts != AV_NOPTS_VALUE)
        pkt->pts -= ticks;
    if (pkt->dts != AV_NOPTS_VALUE)
        pkt->dts -= ticks;
}

/* Same timestamp conversion as ffmpeg CLI mux_fixup_ts(): audio streamcopy
 * from coarse time bases (e.g. Matroska 1/1000) uses av_rescale_delta so
 * frame timing does not drift. */
static void rescale_packet_ts(MuxStream *ms, AVStream *ost, AVPacket *pkt)
{
    AVCodecParameters *par = ost->codecpar;
    if (par->codec_type == AVMEDIA_TYPE_AUDIO &&
        pkt->dts != AV_NOPTS_VALUE && par->sample_rate > 0) {
        int duration = av_get_audio_frame_duration2(par, pkt->size);
        if (!duration)
            duration = par->frame_size;
        pkt->dts = av_rescale_delta(ms->tb, pkt->dts,
                                    (AVRational){1, par->sample_rate}, duration,
                                    &ms->ts_rescale_delta_last, ost->time_base);
        pkt->pts = pkt->dts;
        pkt->duration = av_rescale_q(pkt->duration, ms->tb, ost->time_base);
        if (pkt->duration <= 0 && duration > 0) {
            /* Matroska audio blocks may carry no duration; movenc needs a
             * non-zero final sample duration or it drops the last packet. */
            pkt->duration = av_rescale_q(duration,
                                         (AVRational){1, par->sample_rate},
                                         ost->time_base);
        }
    } else {
        av_packet_rescale_ts(pkt, ms->tb, ost->time_base);
    }
}

/* Mirrors fftools/ffmpeg_mux.c mux_fixup_ts(): repair invalid/missing
 * timestamps that some containers (notably Matroska, which only stores PTS)
 * produce, while leaving valid PTS/DTS untouched. */
static void fixup_packet_ts(MuxStream *ms, AVPacket *pkt)
{
    if (pkt->dts != AV_NOPTS_VALUE && pkt->pts != AV_NOPTS_VALUE &&
        pkt->dts > pkt->pts) {
        int64_t lo = pkt->pts - 1;
        int64_t hi = pkt->dts - 1;
        int64_t v = ms->last_mux_dts;
        if (v < lo)
            v = lo;
        if (v > hi)
            v = hi;
        pkt->pts = pkt->dts = v + 1;
    }
    if (pkt->dts != AV_NOPTS_VALUE && ms->last_mux_dts != AV_NOPTS_VALUE) {
        int64_t max = ms->last_mux_dts + 1;
        if (pkt->dts < max) {
            if (pkt->pts >= pkt->dts && pkt->pts < max)
                pkt->pts = max;
            pkt->dts = max;
        }
    }
    if (pkt->dts != AV_NOPTS_VALUE)
        ms->last_mux_dts = pkt->dts;
}

static int read_next_for(pili_mux_handle *h, MuxInput *in, int stream_index,
                         AVPacket *pkt)
{
    for (;;) {
        int ret;
        if (is_canceled(h))
            return -2;
        ret = av_read_frame(in->fmt, pkt);
        if (ret == AVERROR_EOF)
            return 0;
        if (ret < 0)
            return ret;
        if (pkt->stream_index == stream_index)
            return 1;
        av_packet_unref(pkt);
    }
}

static void cleanup_mux(MuxInput *inputs, int n_inputs, MuxStream *streams,
                        int n_streams, AVFormatContext **ocp, int output_touched)
{
    int i;
    for (i = 0; i < n_streams; i++) {
        if (streams[i].pending)
            av_packet_free(&streams[i].pending);
    }
    if (ocp && *ocp) {
        if ((*ocp)->pb)
            avio_closep(&(*ocp)->pb);
        avformat_free_context(*ocp);
        *ocp = NULL;
    }
    for (i = 0; i < n_inputs; i++) {
        if (inputs[i].fmt)
            avformat_close_input(&inputs[i].fmt);
    }
    (void)output_touched;
}

static void run_mux(pili_mux_handle *h)
{
    MuxInput inputs[PILI_MUX_MAX_INPUTS];
    MuxStream streams[2];
    AVFormatContext *oc = NULL;
    const char *muxer_name = NULL;
    int n_inputs = h->input_count;
    int n_streams = 0;
    int sel_in[2] = {-1, -1};
    int sel_st[2] = {-1, -1};
    int has_v = 0, has_a = 0;
    int single_source = 0;
    int output_touched = 0;
    int cancel_flag_state = 0;
    int32_t err = PILI_MUX_OK;
    int64_t origin_us = 0;
    int origin_known = 0;
    int64_t total_bytes = 0;
    int i, k;
    int ret;

    memset(inputs, 0, sizeof(inputs));
    memset(streams, 0, sizeof(streams));

    /* 1. Open inputs. */
    for (i = 0; i < n_inputs; i++) {
        ret = avformat_open_input(&inputs[i].fmt, h->inputs[i], NULL, NULL);
        if (ret < 0) {
            char eb[AV_ERROR_MAX_STRING_SIZE];
            av_strerror(ret, eb, sizeof(eb));
            set_error(h, PILI_MUX_ERR_INPUT_OPEN, "cannot open input '%s': %s",
                      h->inputs[i], eb);
            err = PILI_MUX_ERR_INPUT_OPEN;
            goto fail;
        }
        ret = avformat_find_stream_info(inputs[i].fmt, NULL);
        if (ret < 0 && inputs[i].fmt->nb_streams == 0) {
            char eb[AV_ERROR_MAX_STRING_SIZE];
            av_strerror(ret, eb, sizeof(eb));
            set_error(h, PILI_MUX_ERR_INPUT_OPEN,
                      "cannot read stream info from '%s': %s", h->inputs[i], eb);
            err = PILI_MUX_ERR_INPUT_OPEN;
            goto fail;
        }
        inputs[i].size = avio_size(inputs[i].fmt->pb);
        if (inputs[i].size < 0)
            inputs[i].size = file_size_64(h->inputs[i]);
        if (inputs[i].size > 0)
            total_bytes += inputs[i].size;
    }
    atomic_store_explicit(&h->total, total_bytes, memory_order_relaxed);

    /* 2. Pick first video and first audio stream across inputs. */
    for (i = 0; i < n_inputs; i++) {
        unsigned int j;
        for (j = 0; j < inputs[i].fmt->nb_streams; j++) {
            AVStream *st = inputs[i].fmt->streams[j];
            AVCodecParameters *par = st->codecpar;
            if (!par)
                continue;
            if (par->codec_type == AVMEDIA_TYPE_VIDEO &&
                !(st->disposition & AV_DISPOSITION_ATTACHED_PIC) &&
                sel_in[0] < 0) {
                sel_in[0] = i;
                sel_st[0] = (int)j;
            } else if (par->codec_type == AVMEDIA_TYPE_AUDIO && sel_in[1] < 0) {
                sel_in[1] = i;
                sel_st[1] = (int)j;
            }
        }
    }
    has_v = sel_in[0] >= 0;
    has_a = sel_in[1] >= 0;
    if (!has_v && !has_a) {
        set_error(h, PILI_MUX_ERR_NO_STREAM, "no audio or video stream found in inputs");
        err = PILI_MUX_ERR_NO_STREAM;
        goto fail;
    }

    {
        enum AVCodecID vc = has_v ? inputs[sel_in[0]].fmt->streams[sel_st[0]]->codecpar->codec_id
                                  : AV_CODEC_ID_NONE;
        enum AVCodecID ac = has_a ? inputs[sel_in[1]].fmt->streams[sel_st[1]]->codecpar->codec_id
                                  : AV_CODEC_ID_NONE;
        err = select_muxer(h, has_v, vc, has_a, ac, &muxer_name);
        if (err != PILI_MUX_OK)
            goto fail;
    }

    /* 3. Create output context and streams. */
    ret = avformat_alloc_output_context2(&oc, NULL, muxer_name, h->output);
    if (ret < 0 || !oc) {
        char eb[AV_ERROR_MAX_STRING_SIZE];
        av_strerror(ret, eb, sizeof(eb));
        set_error(h, PILI_MUX_ERR_MUX, "cannot create '%s' muxer: %s",
                  muxer_name, eb);
        err = PILI_MUX_ERR_MUX;
        goto fail;
    }
    /* Match FFmpeg's "muxer leniency": needed for dvcC/dvvC boxes and
     * experimental stream copy labels in MP4. */
    oc->strict_std_compliance = FF_COMPLIANCE_UNOFFICIAL;
    oc->flags |= AVFMT_FLAG_AUTO_BSF;

    for (k = 0; k < 2; k++) {
        AVStream *ist, *ost;
        if (sel_in[k] < 0)
            continue;
        ist = inputs[sel_in[k]].fmt->streams[sel_st[k]];
        ost = avformat_new_stream(oc, NULL);
        if (!ost) {
            set_error(h, PILI_MUX_ERR_OUT_OF_MEMORY, "out of memory creating output stream");
            err = PILI_MUX_ERR_OUT_OF_MEMORY;
            goto fail;
        }
        ret = avcodec_parameters_copy(ost->codecpar, ist->codecpar);
        if (ret < 0) {
            char eb[AV_ERROR_MAX_STRING_SIZE];
            av_strerror(ret, eb, sizeof(eb));
            set_error(h, PILI_MUX_ERR_MUX, "cannot copy codec parameters: %s", eb);
            err = PILI_MUX_ERR_MUX;
            goto fail;
        }
        /* Without decoders libavcodec never fills AAC frame_size from
         * AudioSpecificConfig; MP4 muxing and audio duration need it. */
        if (ost->codecpar->codec_id == AV_CODEC_ID_AAC &&
            ost->codecpar->frame_size <= 0)
            ost->codecpar->frame_size = 1024;
        ost->time_base = ist->time_base;
        ost->avg_frame_rate = ist->avg_frame_rate;
        ost->r_frame_rate = ist->r_frame_rate;
        ost->sample_aspect_ratio = ist->sample_aspect_ratio;
        ost->disposition = ist->disposition;
        if (ist->metadata)
            av_dict_copy(&ost->metadata, ist->metadata, 0);

        /* Matroska blocks only carry PTS: the demuxer mirrors PTS into DTS,
         * which is not a valid monotonic DTS for B-frame video. When writing
         * MP4/M4A, let libavformat derive DTS from PTS (2-frame reorder
         * window) instead of trusting the mirrored DTS. */
        if (ist->codecpar->codec_type == AVMEDIA_TYPE_VIDEO &&
            (strcmp(muxer_name, "mp4") == 0 || strcmp(muxer_name, "ipod") == 0) &&
            inputs[sel_in[k]].fmt->iformat && inputs[sel_in[k]].fmt->iformat->name &&
            strncmp(inputs[sel_in[k]].fmt->iformat->name, "matroska", 8) == 0) {
            ost->codecpar->video_delay = 2;
            streams[n_streams].derive_dts_delay = 1;
        }
        if (getenv("PILI_MUX_DEBUG"))
            fprintf(stderr, "pili setup k=%d type=%d ifmt=%s muxer=%s delay=%d\n",
                    k, ist->codecpar->codec_type,
                    inputs[sel_in[k]].fmt->iformat && inputs[sel_in[k]].fmt->iformat->name
                        ? inputs[sel_in[k]].fmt->iformat->name : "(null)",
                    muxer_name, streams[n_streams].derive_dts_delay);

        streams[n_streams].in_idx = sel_in[k];
        streams[n_streams].in_stream_idx = sel_st[k];
        streams[n_streams].out_idx = n_streams;
        streams[n_streams].tb = ist->time_base;
        streams[n_streams].eof = 0;
        streams[n_streams].last_mux_dts = AV_NOPTS_VALUE;
        streams[n_streams].ts_rescale_delta_last = AV_NOPTS_VALUE;
        streams[n_streams].pending = av_packet_alloc();
        if (!streams[n_streams].pending) {
            set_error(h, PILI_MUX_ERR_OUT_OF_MEMORY, "out of memory allocating packet");
            err = PILI_MUX_ERR_OUT_OF_MEMORY;
            goto fail;
        }
        n_streams++;
    }

    ret = avio_open(&oc->pb, h->output, AVIO_FLAG_WRITE);
    if (ret < 0) {
        char eb[AV_ERROR_MAX_STRING_SIZE];
        av_strerror(ret, eb, sizeof(eb));
        set_error(h, PILI_MUX_ERR_WRITE, "cannot open output '%s' for writing: %s",
                  h->output, eb);
        err = PILI_MUX_ERR_WRITE;
        goto fail;
    }
    output_touched = 1;

    ret = avformat_write_header(oc, NULL);
    if (ret < 0) {
        char eb[AV_ERROR_MAX_STRING_SIZE];
        av_strerror(ret, eb, sizeof(eb));
        set_error(h, PILI_MUX_ERR_MUX, "cannot write %s header: %s", muxer_name, eb);
        err = PILI_MUX_ERR_MUX;
        goto fail;
    }
    update_progress(h, oc);

    single_source = (n_streams == 1) ||
                    (n_streams == 2 && streams[0].in_idx == streams[1].in_idx);

    if (single_source) {
        MuxInput *in = &inputs[streams[0].in_idx];
        AVPacket *pkt = streams[0].pending;
        /* For mp4/m4a origin is the format start time (same as ffmpeg's
         * input start); for mkv/flac we use the first selected packet's DTS
         * so all output timestamps stay non-negative. */
        if (strcmp(muxer_name, "mp4") == 0 || strcmp(muxer_name, "ipod") == 0) {
            if (in->fmt->start_time != AV_NOPTS_VALUE) {
                origin_us = in->fmt->start_time;
                origin_known = 1;
            }
        }
        for (;;) {
            int out_idx = -1;
            if (is_canceled(h)) {
                cancel_flag_state = 1;
                goto fail;
            }
            ret = av_read_frame(in->fmt, pkt);
            if (ret == AVERROR_EOF)
                break;
            if (ret < 0) {
                char eb[AV_ERROR_MAX_STRING_SIZE];
                av_strerror(ret, eb, sizeof(eb));
                set_error(h, PILI_MUX_ERR_MUX, "error reading input '%s': %s",
                          h->inputs[streams[0].in_idx], eb);
                err = PILI_MUX_ERR_MUX;
                goto fail;
            }
            for (k = 0; k < n_streams; k++) {
                if (streams[k].in_stream_idx == pkt->stream_index) {
                    out_idx = k;
                    break;
                }
            }
            if (out_idx < 0) {
                av_packet_unref(pkt);
                continue;
            }
            if (!origin_known) {
                int64_t t = pkt->dts != AV_NOPTS_VALUE ? pkt->dts : pkt->pts;
                if (t == AV_NOPTS_VALUE)
                    t = 0;
                origin_us = av_rescale_q(t, streams[out_idx].tb, AV_TIME_BASE_Q);
                origin_known = 1;
            }
            if (streams[out_idx].derive_dts_delay &&
                pkt->dts == pkt->pts)
                pkt->dts = AV_NOPTS_VALUE;
            shift_packet(pkt, streams[out_idx].tb, origin_us);
            rescale_packet_ts(&streams[out_idx],
                              oc->streams[streams[out_idx].out_idx], pkt);
            if (getenv("PILI_MUX_DEBUG"))
                fprintf(stderr, "pili: single out=%d tb=%d/%d pts=%lld dts=%lld dur=%lld size=%d origin_us=%lld\n",
                        streams[out_idx].out_idx,
                        oc->streams[streams[out_idx].out_idx]->time_base.num,
                        oc->streams[streams[out_idx].out_idx]->time_base.den,
                        (long long)pkt->pts, (long long)pkt->dts,
                        (long long)pkt->duration, pkt->size, (long long)origin_us);
            fixup_packet_ts(&streams[out_idx], pkt);
            pkt->stream_index = streams[out_idx].out_idx;
            pkt->pos = -1;
            /* Single-source input is already in demux interleaving order;
             * av_write_frame avoids the interleaver holding the final audio
             * packet past write_trailer for B-frame video streams. */
            ret = av_write_frame(oc, pkt);
            if (getenv("PILI_MUX_DEBUG"))
                fprintf(stderr, "pili: wrote out=%d ret=%d pts=%lld dts=%lld size=%d\n",
                        streams[out_idx].out_idx, ret, (long long)pkt->pts,
                        (long long)pkt->dts, pkt->size);
            av_packet_unref(pkt);
            if (ret < 0) {
                char eb[AV_ERROR_MAX_STRING_SIZE];
                av_strerror(ret, eb, sizeof(eb));
                if (ret == AVERROR(ENOSPC) ||
                    ret == AVERROR(EACCES) || ret == AVERROR(EROFS)) {
                    set_error(h, PILI_MUX_ERR_WRITE, "write failed: %s", eb);
                    err = PILI_MUX_ERR_WRITE;
                } else {
                    set_error(h, PILI_MUX_ERR_MUX, "muxing failed: %s", eb);
                    err = PILI_MUX_ERR_MUX;
                }
                goto fail;
            }
            update_progress(h, oc);
        }
        if (!origin_known) {
            origin_us = 0;
            origin_known = 1;
        }
    } else {
        /* Two-source mode: one selected stream per input. */
        int active = 0;
        int64_t best_dts = 0;
        int best_k = -1;
        for (k = 0; k < n_streams; k++) {
            int r = read_next_for(h, &inputs[streams[k].in_idx],
                                  streams[k].in_stream_idx, streams[k].pending);
            if (r == -2) {
                cancel_flag_state = 1;
                goto fail;
            }
            if (r < 0) {
                char eb[AV_ERROR_MAX_STRING_SIZE];
                av_strerror(r, eb, sizeof(eb));
                set_error(h, PILI_MUX_ERR_MUX, "error reading input '%s': %s",
                          h->inputs[streams[k].in_idx], eb);
                err = PILI_MUX_ERR_MUX;
                goto fail;
            }
            if (r == 0) {
                streams[k].eof = 1;
            } else {
                active = 1;
            }
        }
        if (strcmp(muxer_name, "mp4") == 0 || strcmp(muxer_name, "ipod") == 0) {
            int64_t best = AV_NOPTS_VALUE;
            for (k = 0; k < n_streams; k++) {
                AVFormatContext *fmt = inputs[streams[k].in_idx].fmt;
                int64_t t;
                if (fmt->start_time != AV_NOPTS_VALUE) {
                    t = fmt->start_time;
                } else if (!streams[k].eof) {
                    AVPacket *p = streams[k].pending;
                    int64_t raw = p->pts != AV_NOPTS_VALUE ? p->pts : p->dts;
                    t = raw == AV_NOPTS_VALUE ? 0
                        : av_rescale_q(raw, streams[k].tb, AV_TIME_BASE_Q);
                } else {
                    t = 0;
                }
                if (best == AV_NOPTS_VALUE || t < best)
                    best = t;
            }
            origin_us = best == AV_NOPTS_VALUE ? 0 : best;
        } else {
            int64_t best = AV_NOPTS_VALUE;
            for (k = 0; k < n_streams; k++) {
                int64_t t;
                if (streams[k].eof)
                    continue;
                {
                    AVPacket *p = streams[k].pending;
                    int64_t raw = p->dts != AV_NOPTS_VALUE ? p->dts : p->pts;
                    if (raw == AV_NOPTS_VALUE)
                        raw = 0;
                    t = av_rescale_q(raw, streams[k].tb, AV_TIME_BASE_Q);
                }
                if (best == AV_NOPTS_VALUE || t < best)
                    best = t;
            }
            origin_us = best == AV_NOPTS_VALUE ? 0 : best;
        }
        origin_known = 1;

        while (active) {
            if (is_canceled(h)) {
                cancel_flag_state = 1;
                goto fail;
            }
            best_k = -1;
            best_dts = 0;
            active = 0;
            for (k = 0; k < n_streams; k++) {
                int64_t ts;
                AVPacket *p;
                if (streams[k].eof)
                    continue;
                active = 1;
                p = streams[k].pending;
                ts = p->dts != AV_NOPTS_VALUE ? p->dts : p->pts;
                if (ts == AV_NOPTS_VALUE)
                    ts = 0;
                if (best_k < 0 || ts < best_dts) {
                    best_k = k;
                    best_dts = ts;
                }
            }
            if (best_k < 0)
                break;
            {
                AVPacket *p = streams[best_k].pending;
                if (streams[best_k].derive_dts_delay && p->dts == p->pts)
                    p->dts = AV_NOPTS_VALUE;
                shift_packet(p, streams[best_k].tb, origin_us);
                rescale_packet_ts(&streams[best_k],
                                  oc->streams[streams[best_k].out_idx], p);
                fixup_packet_ts(&streams[best_k], p);
                p->stream_index = streams[best_k].out_idx;
                p->pos = -1;
                ret = av_interleaved_write_frame(oc, p);
                if (ret < 0) {
                    char eb[AV_ERROR_MAX_STRING_SIZE];
                    av_strerror(ret, eb, sizeof(eb));
                    if (ret == AVERROR(ENOSPC) ||
                        ret == AVERROR(EACCES) || ret == AVERROR(EROFS)) {
                        set_error(h, PILI_MUX_ERR_WRITE, "write failed: %s", eb);
                        err = PILI_MUX_ERR_WRITE;
                    } else {
                        set_error(h, PILI_MUX_ERR_MUX, "muxing failed: %s", eb);
                        err = PILI_MUX_ERR_MUX;
                    }
                    goto fail;
                }
                update_progress(h, oc);
            }
            {
                int r = read_next_for(h, &inputs[streams[best_k].in_idx],
                                      streams[best_k].in_stream_idx,
                                      streams[best_k].pending);
                if (r == -2) {
                    cancel_flag_state = 1;
                    goto fail;
                }
                if (r == 0) {
                    streams[best_k].eof = 1;
                } else if (r < 0) {
                    char eb[AV_ERROR_MAX_STRING_SIZE];
                    av_strerror(r, eb, sizeof(eb));
                    set_error(h, PILI_MUX_ERR_MUX, "error reading input '%s': %s",
                              h->inputs[streams[best_k].in_idx], eb);
                    err = PILI_MUX_ERR_MUX;
                    goto fail;
                }
            }
        }
    }

    /* 4. Flush interleaver, write trailer and close output. */
    ret = av_interleaved_write_frame(oc, NULL);
    if (ret < 0) {
        char eb[AV_ERROR_MAX_STRING_SIZE];
        av_strerror(ret, eb, sizeof(eb));
        set_error(h, PILI_MUX_ERR_MUX, "cannot flush interleaver: %s", eb);
        err = PILI_MUX_ERR_MUX;
        goto fail;
    }
    update_progress(h, oc);
    ret = av_write_trailer(oc);
    if (ret < 0) {
        char eb[AV_ERROR_MAX_STRING_SIZE];
        av_strerror(ret, eb, sizeof(eb));
        set_error(h, PILI_MUX_ERR_MUX, "cannot finalize %s output: %s",
                  muxer_name, eb);
        err = PILI_MUX_ERR_MUX;
        goto fail;
    }
    ret = avio_closep(&oc->pb);
    if (ret < 0) {
        set_error(h, PILI_MUX_ERR_WRITE, "cannot close output file");
        err = PILI_MUX_ERR_WRITE;
        goto fail;
    }

    /* 5. Probe-based verification of the produced file. */
    {
        pili_mux_probe_result pr;
        char eb[512];
        int64_t out_size;
        int expect_v = has_v, expect_a = has_a;
        int64_t exp = 0;
        int used_inputs[PILI_MUX_MAX_INPUTS];
        memset(used_inputs, 0, sizeof(used_inputs));
        memset(&pr, 0, sizeof(pr));
        for (k = 0; k < n_streams; k++)
            used_inputs[streams[k].in_idx] = 1;
        for (i = 0; i < n_inputs; i++) {
            int64_t dur, st, off, endt;
            if (!used_inputs[i])
                continue;
            dur = pili_input_duration_us(inputs[i].fmt);
            if (dur <= 0)
                continue;
            st = pili_input_start_us(inputs[i].fmt);
            off = st - origin_us;
            if (off < 0)
                off = 0;
            endt = off + dur;
            if (endt > exp)
                exp = endt;
        }

        out_size = file_size_64(h->output);
        if (out_size <= 0) {
            set_error(h, PILI_MUX_ERR_VERIFY, "verification failed: output file is empty");
            err = PILI_MUX_ERR_VERIFY;
            goto fail;
        }
        ret = pili_probe_impl(h->output, &pr, eb, sizeof(eb));
        if (ret != PILI_MUX_OK) {
            set_error(h, PILI_MUX_ERR_VERIFY, "verification probe failed: %s", eb);
            err = PILI_MUX_ERR_VERIFY;
            goto fail;
        }
        if (expect_v && !pr.has_video) {
            set_error(h, PILI_MUX_ERR_VERIFY, "verification failed: output has no video stream");
            err = PILI_MUX_ERR_VERIFY;
            goto fail;
        }
        if (expect_a && !pr.has_audio) {
            set_error(h, PILI_MUX_ERR_VERIFY, "verification failed: output has no audio stream");
            err = PILI_MUX_ERR_VERIFY;
            goto fail;
        }
        if (pr.duration_us <= 0) {
            set_error(h, PILI_MUX_ERR_VERIFY, "verification failed: output duration is unknown or zero");
            err = PILI_MUX_ERR_VERIFY;
            goto fail;
        }
        if (exp > 0) {
            int64_t diff = pr.duration_us - exp;
            int64_t tol = exp / 7;
            if (tol < 1500000)
                tol = 1500000;
            if (diff < 0)
                diff = -diff;
            if (diff > tol) {
                set_error(h, PILI_MUX_ERR_VERIFY,
                          "verification failed: duration mismatch (expected about %.3fs, got %.3fs)",
                          (double)exp / 1000000.0, (double)pr.duration_us / 1000000.0);
                err = PILI_MUX_ERR_VERIFY;
                goto fail;
            }
        }
        atomic_store_explicit(&h->written, out_size, memory_order_relaxed);
        atomic_store_explicit(&h->total, out_size, memory_order_relaxed);
    }

    cleanup_mux(inputs, n_inputs, streams, n_streams, &oc, output_touched);
    atomic_store_explicit(&h->status, PILI_MUX_STATUS_DONE, memory_order_release);
    return;

fail:
    if (err == PILI_MUX_ERR_CANCELED || cancel_flag_state) {
        err = PILI_MUX_ERR_CANCELED;
        set_error(h, PILI_MUX_ERR_CANCELED, "canceled");
    }
    if (oc) {
        if (oc->pb)
            avio_closep(&oc->pb);
    }
    cleanup_mux(inputs, n_inputs, streams, n_streams, &oc, output_touched);
    if (output_touched) {
        remove_output_file(h->output);
    }
    atomic_store_explicit(&h->status,
                          (err == PILI_MUX_ERR_CANCELED) ? PILI_MUX_STATUS_CANCELED
                                                         : PILI_MUX_STATUS_FAILED,
                          memory_order_release);
}

#ifdef _WIN32
static unsigned __stdcall mux_thread_entry(void *arg)
{
    run_mux((pili_mux_handle *)arg);
    return 0;
}
#else
static void *mux_thread_entry(void *arg)
{
    run_mux((pili_mux_handle *)arg);
    return NULL;
}
#endif

PILI_MUX_API int32_t pili_mux_start(pili_mux_handle *h)
{
    if (!h)
        return PILI_MUX_ERR_INVALID_ARG;
    if (h->thread_started)
        return PILI_MUX_ERR_INVALID_ARG;
    atomic_store_explicit(&h->status, PILI_MUX_STATUS_RUNNING, memory_order_release);
#ifdef _WIN32
    h->thread = (HANDLE)_beginthreadex(NULL, 0, mux_thread_entry, h, 0, NULL);
    if (!h->thread) {
        set_error(h, PILI_MUX_ERR_THREAD, "failed to create worker thread");
        atomic_store_explicit(&h->status, PILI_MUX_STATUS_FAILED, memory_order_release);
        return PILI_MUX_ERR_THREAD;
    }
#else
    {
        int rc = pthread_create(&h->thread, NULL, mux_thread_entry, h);
        if (rc != 0) {
            set_error(h, PILI_MUX_ERR_THREAD, "failed to create worker thread (%d)", rc);
            atomic_store_explicit(&h->status, PILI_MUX_STATUS_FAILED, memory_order_release);
            return PILI_MUX_ERR_THREAD;
        }
    }
#endif
    h->thread_started = 1;
    return PILI_MUX_OK;
}

PILI_MUX_API int32_t pili_mux_poll(pili_mux_handle *h)
{
    if (!h)
        return PILI_MUX_STATUS_FAILED;
    return atomic_load_explicit(&h->status, memory_order_acquire);
}

PILI_MUX_API void pili_mux_get_progress(pili_mux_handle *h, int64_t *written, int64_t *total)
{
    int64_t w = 0, t = 0;
    if (h) {
        w = atomic_load_explicit(&h->written, memory_order_relaxed);
        t = atomic_load_explicit(&h->total, memory_order_relaxed);
    }
    if (written)
        *written = w;
    if (total)
        *total = t;
}

PILI_MUX_API int32_t pili_mux_get_error(pili_mux_handle *h, char *errbuf, int32_t errbuf_size)
{
    if (!h) {
        if (errbuf && errbuf_size > 0)
            errbuf[0] = '\0';
        return PILI_MUX_ERR_INVALID_ARG;
    }
    if (errbuf && errbuf_size > 0) {
        snprintf(errbuf, (size_t)errbuf_size, "%s", h->err_msg);
        errbuf[errbuf_size - 1] = '\0';
    }
    return h->err_code;
}

PILI_MUX_API void pili_mux_cancel(pili_mux_handle *h)
{
    if (h)
        atomic_store_explicit(&h->cancel_requested, 1, memory_order_relaxed);
}

PILI_MUX_API void pili_mux_destroy(pili_mux_handle *h)
{
    int i;
    if (!h)
        return;
    if (h->thread_started) {
#ifdef _WIN32
        WaitForSingleObject(h->thread, INFINITE);
        CloseHandle(h->thread);
#else
        pthread_join(h->thread, NULL);
#endif
    }
    for (i = 0; i < PILI_MUX_MAX_INPUTS; i++)
        free(h->inputs[i]);
    free(h->output);
    free(h->container);
    free(h);
}
