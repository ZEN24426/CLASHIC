#ifndef CLASHIC_CORE_NAPI_EPOCH_H
#define CLASHIC_CORE_NAPI_EPOCH_H

#include <stdbool.h>
#include <napi/native_api.h>
#include "core_stop_epoch.h"

static inline bool clashic_napi_parse_epoch(napi_env env, napi_value value, uint64_t *out)
{
    char text[21] = { 0 };
    size_t length = 0;
    size_t written = 0;
    /* Query the full length first so a truncated string cannot become a valid epoch. */
    return napi_get_value_string_utf8(env, value, NULL, 0, &length) == napi_ok &&
        length > 0 && length < sizeof(text) &&
        napi_get_value_string_utf8(env, value, text, sizeof(text), &written) == napi_ok &&
        written == length && clashic_parse_stop_epoch(text, written, out);
}

#endif
