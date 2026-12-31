#ifndef PILI_MUX_H
#define PILI_MUX_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32)
#  if defined(PILI_MUX_BUILD)
#    define PILI_MUX_API __declspec(dllexport)
#  else
#    define PILI_MUX_API __declspec(dllimport)
#  endif
#elif defined(__GNUC__)
#  define PILI_MUX_API __attribute__((visibility("default")))
#else
#  define PILI_MUX_API
#endif

/* ABI version of this header. Bump on incompatible struct/layout changes. */
#define PILI_MUX_ABI_VERSION 1

enum {
    PILI_MUX_STATUS_RUNNING = 0,
    PILI_MUX_STATUS_DONE = 1,
    PILI_MUX_STATUS_FAILED = 2,
    PILI_MUX_STATUS_CANCELED = 3
};

enum {
    PILI_MUX_OK = 0,
    PILI_MUX_ERR_INVALID_ARG = 1,
    PILI_MUX_ERR_INPUT_OPEN = 2,
    PILI_MUX_ERR_NO_STREAM = 3,
    PILI_MUX_ERR_UNSUPPORTED_CODEC = 4,
    PILI_MUX_ERR_CONTAINER = 5,
    PILI_MUX_ERR_MUX = 6,
    PILI_MUX_ERR_WRITE = 7,
    PILI_MUX_ERR_VERIFY = 8,
    PILI_MUX_ERR_CANCELED = 9,
    PILI_MUX_ERR_OUT_OF_MEMORY = 10,
    PILI_MUX_ERR_THREAD = 11,
    PILI_MUX_ERR_INTERNAL = 12
};

typedef struct pili_mux_handle pili_mux_handle;

typedef struct pili_mux_probe_result {
    int32_t has_video;
    int32_t has_audio;
    int64_t duration_us; /* -1 when unknown */
    char video_codecs[256]; /* comma separated codec names */
    char audio_codecs[256]; /* comma separated codec names */
} pili_mux_probe_result;

/* Return the bundled FFmpeg/libavformat version string. */
PILI_MUX_API const char *pili_mux_version(void);

/*
 * Create a mux job. input_count must be 1..8. Paths are copied.
 * cancel_flag may be NULL; when non-NULL it must stay valid until
 * pili_mux_destroy(). The worker polls it atomically; Dart can set it with
 * pili_mux_set_cancel_flag() from another isolate/thread.
 * Returns NULL on argument error and fills errbuf.
 */
PILI_MUX_API pili_mux_handle *pili_mux_create(const char *const *inputs, int32_t input_count,
    const char *output_path, const char *container, int32_t *cancel_flag,
    char *errbuf, int32_t errbuf_size);

/* Start the worker thread. Returns PILI_MUX_OK or an error code. */
PILI_MUX_API int32_t pili_mux_start(pili_mux_handle *h);

/* Non-blocking status poll: one of PILI_MUX_STATUS_*. */
PILI_MUX_API int32_t pili_mux_poll(pili_mux_handle *h);

/* Current progress in bytes. At success both values equal the output size. */
PILI_MUX_API void pili_mux_get_progress(pili_mux_handle *h, int64_t *written, int64_t *total);

/* Error code of a failed/canceled job; copies message into errbuf. */
PILI_MUX_API int32_t pili_mux_get_error(pili_mux_handle *h, char *errbuf, int32_t errbuf_size);

/* Request cancellation (atomic). Safe to call from another thread. */
PILI_MUX_API void pili_mux_cancel(pili_mux_handle *h);

/* Join the worker thread (if any) and free the handle. */
PILI_MUX_API void pili_mux_destroy(pili_mux_handle *h);

/* Atomically store into a cancel flag allocated by the caller (calloc). */
PILI_MUX_API void pili_mux_set_cancel_flag(int32_t *flag, int32_t value);

/*
 * Probe a media file. Never writes to it. Returns PILI_MUX_OK on success.
 * Codec name lists are comma separated ("h264,hevc" / "aac"). duration_us is
 * -1 when the container does not expose a duration.
 */
PILI_MUX_API int32_t pili_mux_probe(const char *path, pili_mux_probe_result *out,
    char *errbuf, int32_t errbuf_size);

#ifdef __cplusplus
}
#endif

#endif /* PILI_MUX_H */
