#ifndef CLASHIC_NODE_NAMES_TEST
#include <napi/native_api.h>
#include <dlfcn.h>
#endif
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define MAX_INPUT (256u * 1024u)
#define MAX_NODES 1000u
#define MAX_NAME 512u
#define MAX_NAMES_BYTES (128u * 1024u)
#define MAX_ENCODED (2u + 2u * MAX_NODES + MAX_NAMES_BYTES)

extern bool ClashicInspectionAcquire(void);
extern void ClashicInspectionRelease(void);
typedef int (*NodeNamesFn)(void *, int, unsigned char **, size_t *);
typedef void (*NodeNamesFreeFn)(unsigned char *, size_t);

typedef struct {
    napi_async_work work;
    napi_deferred deferred;
    uint8_t *input;
    size_t length;
    unsigned char *output;
    size_t output_len;
    NodeNamesFreeFn output_free;
    int ok;
} NameWork;

static void erase(void *ptr, size_t len)
{
    volatile unsigned char *b = (volatile unsigned char *)ptr;
    while (len-- != 0) *b++ = 0;
}

static int parse_names(napi_env env, const uint8_t *b, size_t length, napi_value *result)
{
    if (b == NULL || length < 2 || length > MAX_ENCODED) return 0;
    size_t count = (size_t)b[0] | ((size_t)b[1] << 8);
    if (count == 0 || count > MAX_NODES || napi_create_array_with_length(env, count, result) != napi_ok) return 0;
    size_t at = 2, sum = 0;
    for (size_t i = 0; i < count; ++i) {
        if (length - at < 2) return 0;
        size_t n = (size_t)b[at] | ((size_t)b[at + 1] << 8);
        at += 2;
        if (n == 0 || n > MAX_NAME || n > length - at || sum + n > MAX_NAMES_BYTES || memchr(b + at, 0, n)) return 0;
        napi_value value = NULL;
        if (napi_create_string_utf8(env, (const char *)(b + at), n, &value) != napi_ok ||
            napi_set_element(env, *result, (uint32_t)i, value) != napi_ok) return 0;
        at += n; sum += n;
    }
    return at == length;
}

#ifndef CLASHIC_NODE_NAMES_TEST
static void execute(napi_env env, void *data)
{
    (void)env;
    NameWork *w = (NameWork *)data;
    static void *core;
    if (core == NULL) core = dlopen("libclashic_core.so", RTLD_NOW | RTLD_LOCAL);
    NodeNamesFn names = core == NULL ? NULL : (NodeNamesFn)dlsym(core, "ClashicNodeNames");
    w->output_free = core == NULL ? NULL : (NodeNamesFreeFn)dlsym(core, "ClashicFreeNodeNames");
    if (names != NULL && w->output_free != NULL) {
        w->ok = names(w->input, (int)w->length, &w->output, &w->output_len) == 1;
    }
    erase(w->input, w->length);
}

#endif

static void reject(napi_env env, napi_deferred deferred)
{
    napi_value message = NULL, error = NULL;
    if (napi_create_string_utf8(env, "node names unavailable", NAPI_AUTO_LENGTH, &message) == napi_ok &&
        napi_create_error(env, NULL, message, &error) == napi_ok) (void)napi_reject_deferred(env, deferred, error);
}

static void complete(napi_env env, napi_status status, void *data)
{
    NameWork *w = (NameWork *)data;
    napi_value result = NULL;
    ClashicInspectionRelease();
    if (env != NULL) {
        if (status == napi_ok && w->ok && parse_names(env, w->output, w->output_len, &result)) {
            if (napi_resolve_deferred(env, w->deferred, result) != napi_ok) reject(env, w->deferred);
        } else reject(env, w->deferred);
        if (w->work != NULL) (void)napi_delete_async_work(env, w->work);
    }
    if (w->output != NULL && w->output_free != NULL) w->output_free(w->output, w->output_len);
    if (w->input != NULL) { erase(w->input, w->length); free(w->input); }
    erase(w, sizeof(*w));
    free(w);
}

#ifndef CLASHIC_NODE_NAMES_TEST
napi_value ClashicNodeNamesAsync(napi_env env, napi_callback_info info)
{
    napi_value arg = NULL, promise = NULL, name = NULL;
    size_t argc = 1, length = 0;
    void *source = NULL;
    bool is_buffer = false;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        napi_is_arraybuffer(env, arg, &is_buffer) != napi_ok || !is_buffer ||
        napi_get_arraybuffer_info(env, arg, &source, &length) != napi_ok ||
        source == NULL || length == 0 || length > MAX_INPUT) {
        napi_throw_type_error(env, NULL, "invalid configuration input");
        return NULL;
    }
    if (!ClashicInspectionAcquire()) { napi_throw_error(env, NULL, "configuration check busy"); return NULL; }
    NameWork *w = (NameWork *)calloc(1, sizeof(*w));
    if (w != NULL) { w->input = (uint8_t *)malloc(length); w->length = length; }
    if (w == NULL || w->input == NULL) {
        if (w != NULL) free(w);
        ClashicInspectionRelease(); napi_throw_error(env, NULL, "node names unavailable"); return NULL;
    }
    memcpy(w->input, source, length);
    if (napi_create_promise(env, &w->deferred, &promise) != napi_ok ||
        napi_create_string_utf8(env, "node name inspection", NAPI_AUTO_LENGTH, &name) != napi_ok ||
        napi_create_async_work(env, NULL, name, execute, complete, w, &w->work) != napi_ok ||
        napi_queue_async_work(env, w->work) != napi_ok) {
        if (w->work != NULL) (void)napi_delete_async_work(env, w->work);
        erase(w->input, w->length); free(w->input); erase(w, sizeof(*w)); free(w);
        ClashicInspectionRelease(); napi_throw_error(env, NULL, "node names unavailable"); return NULL;
    }
    return promise;
}

#endif


