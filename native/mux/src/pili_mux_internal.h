#ifndef PILI_MUX_INTERNAL_H
#define PILI_MUX_INTERNAL_H

#include "pili_mux.h"

int32_t pili_probe_impl(const char *path, pili_mux_probe_result *out,
    char *errbuf, int32_t errbuf_size);
const char *pili_codec_name(int codec_id);
void pili_set_errbuf(char *buf, int32_t size, const char *fmt, ...);
int64_t pili_input_duration_us(void *ic);
int64_t pili_input_start_us(void *ic);

#endif /* PILI_MUX_INTERNAL_H */
