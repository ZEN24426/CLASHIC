#include <stdbool.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <napi/native_api.h>
#include "core_napi_epoch.h"
#ifndef CLASHIC_NODE_RUNTIME_UNIT_TEST
#include <string.h>
#include "libclashic_core.h"
#endif

enum {
    NODE_SNAPSHOT = 1,
    NODE_PROBE = 2,
    NODE_SELECT = 3,
    NODE_AUTO = 4,
    NODE_PROBE_ALL = 5,
    NODE_NAME_MAX = 512,
    NODE_OUTPUT_MAX = 1024 * 1024,
    NODE_TIMEOUT_MAX = 30000,
    NODE_BATCH_PROBE_TIMEOUT_MS = 3000
};

typedef struct {
    napi_async_work work;
    napi_deferred deferred;
    atomic_bool *busy;
    uint64_t epoch;
    unsigned int operation;
    unsigned int timeout;
    size_t name_len;
    unsigned char name[NODE_NAME_MAX];
    unsigned char *output;
    size_t output_len;
} NodeRuntimeWork;

/* A network probe may run concurrently with a snapshot or a selector write. */
static atomic_bool control_busy = false;
static atomic_bool probe_busy = false;
static const char runtime_unavailable[] = "node runtime unavailable";

static void wipe(void *data, size_t length)
{
    volatile unsigned char *bytes = data;
    for (size_t i = 0; i < length; ++i) bytes[i] = 0;
}

static void release_work(NodeRuntimeWork *work)
{
    atomic_bool *busy = work->busy;
    if (work->output != NULL) {
        // A successful Go call writes only the reported prefix. A failed
        // or malformed result provides no reliable length for cleanup.
        size_t wipe_len = work->output_len != 0 ? work->output_len : NODE_OUTPUT_MAX;
        wipe(work->output, wipe_len);
        free(work->output);
    }
    wipe(work, sizeof(*work));
    free(work);
    atomic_store(busy, false);
}

static void reject_work(napi_env env, napi_deferred deferred)
{
    napi_value message = NULL;
    napi_value error = NULL;
    if (napi_create_string_utf8(env, runtime_unavailable, NAPI_AUTO_LENGTH, &message) == napi_ok &&
        napi_create_error(env, NULL, message, &error) == napi_ok) {
        (void)napi_reject_deferred(env, deferred, error);
    }
}

static void execute_work(napi_env env, void *data)
{
    (void)env;
    NodeRuntimeWork *work = data;
    work->output = malloc(NODE_OUTPUT_MAX);
    if (work->output != NULL) {
        size_t written = 0;
        unsigned char *name = work->name_len == 0 ? NULL : work->name;
        int result = ClashicNodeRuntimeAtEpoch(work->operation, name, work->name_len, work->timeout,
            (unsigned long long)work->epoch, work->output, NODE_OUTPUT_MAX, &written);
        if (result == 1 && written > 0 && written <= NODE_OUTPUT_MAX) work->output_len = written;
    }
    wipe(work->name, work->name_len);
}

static void complete_work(napi_env env, napi_status status, void *data)
{
    NodeRuntimeWork *work = data;
    napi_deferred deferred = work->deferred;
    napi_async_work handle = work->work;
    napi_value value = NULL;
    void *bytes = NULL;
    size_t length = work->output_len;
    if (env != NULL && status == napi_ok && length != 0 &&
        napi_create_arraybuffer(env, length, &bytes, &value) == napi_ok && bytes != NULL) {
        memcpy(bytes, work->output, length);
    } else {
        value = NULL;
    }
    release_work(work);
    if (env != NULL) {
        if (value == NULL || napi_resolve_deferred(env, deferred, value) != napi_ok) {
            if (value != NULL) wipe(bytes, length);
            reject_work(env, deferred);
        }
        (void)napi_delete_async_work(env, handle);
    }
}

static bool read_uint(napi_env env, napi_value argument, unsigned int limit, unsigned int *out)
{
    double value = 0;
    if (napi_get_value_double(env, argument, &value) != napi_ok || !(value >= 0 && value <= limit)) return false;
    *out = (unsigned int)value;
    return (double)*out == value;
}

static bool uses_probe_slot(unsigned int operation)
{
    return operation == NODE_PROBE || operation == NODE_PROBE_ALL;
}

static bool valid_request(unsigned int operation, size_t length, unsigned int timeout, const unsigned char *name)
{
    bool needs_name = operation == NODE_PROBE || operation == NODE_SELECT;
    if (operation < NODE_SNAPSHOT || operation > NODE_PROBE_ALL || length > NODE_NAME_MAX) return false;
    if (needs_name != (length != 0) || (length != 0 && name == NULL)) return false;
    if (uses_probe_slot(operation) != (timeout != 0)) return false;
    if (operation == NODE_PROBE_ALL && timeout > NODE_BATCH_PROBE_TIMEOUT_MS) return false;
    for (size_t i = 0; i < length; ++i) if (name[i] == 0) return false;
    return true;
}

napi_value ClashicNodeRuntimeAtEpochAsync(napi_env env, napi_callback_info info)
{
    size_t argc = 4;
    napi_value args[5] = { 0 };
    uint64_t epoch = 0;
    unsigned int operation = 0;
    unsigned int timeout = 0;
    bool is_buffer = false;
    void *raw_name = NULL;
    size_t length = 0;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc != 4 ||
        !clashic_napi_parse_epoch(env, args[0], &epoch) || !read_uint(env, args[1], NODE_PROBE_ALL, &operation) ||
        napi_is_arraybuffer(env, args[2], &is_buffer) != napi_ok || !is_buffer ||
        napi_get_arraybuffer_info(env, args[2], &raw_name, &length) != napi_ok ||
        !read_uint(env, args[3], NODE_TIMEOUT_MAX, &timeout) || !valid_request(operation, length, timeout, raw_name)) {
        napi_throw_type_error(env, NULL, "invalid node runtime arguments");
        return NULL;
    }

    atomic_bool *busy = uses_probe_slot(operation) ? &probe_busy : &control_busy;
    bool expected = false;
    if (!atomic_compare_exchange_strong(busy, &expected, true)) {
        napi_throw_error(env, NULL, runtime_unavailable);
        return NULL;
    }
    NodeRuntimeWork *work = calloc(1, sizeof(*work));
    if (work == NULL) {
        atomic_store(busy, false);
        napi_throw_error(env, NULL, runtime_unavailable);
        return NULL;
    }
    work->busy = busy;
    work->epoch = epoch;
    work->operation = operation;
    work->timeout = timeout;
    work->name_len = length;
    const unsigned char *name = raw_name;
    for (size_t i = 0; i < length; ++i) work->name[i] = name[i];

    napi_value promise = NULL;
    napi_value label = NULL;
    if (napi_create_promise(env, &work->deferred, &promise) != napi_ok ||
        napi_create_string_utf8(env, "clashic node runtime", NAPI_AUTO_LENGTH, &label) != napi_ok ||
        napi_create_async_work(env, NULL, label, execute_work, complete_work, work, &work->work) != napi_ok ||
        napi_queue_async_work(env, work->work) != napi_ok) {
        if (work->work != NULL) (void)napi_delete_async_work(env, work->work);
        release_work(work);
        napi_throw_error(env, NULL, runtime_unavailable);
        return NULL;
    }
    return promise;
}
