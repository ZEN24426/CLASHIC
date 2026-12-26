#include <napi/native_api.h>
#include <stdint.h>
#include <stdlib.h>
#include "core_stop_epoch.h"
#include "core_worker.h"

extern unsigned long long ClashicLifecycleEpoch(void);
extern unsigned long long ClashicCancelLifecycle(void);

typedef struct {
    napi_async_work work;
    napi_deferred deferred;
    int cancel;
    uint64_t epoch;
} ClashicLifecycleWork;

static void run_lifecycle_on_worker(void *ctx)
{
    ClashicLifecycleWork *request = (ClashicLifecycleWork *)ctx;
    /* Even cancel may wait for stopMu; never call it on the UI thread. */
    request->epoch = request->cancel ? ClashicCancelLifecycle() : ClashicLifecycleEpoch();
}

static void ExecuteLifecycle(napi_env env, void *data)
{
    (void)env;
    clashic_core_run_sync(run_lifecycle_on_worker, data);
}

static void RejectLifecycle(napi_env env, napi_deferred deferred)
{
    napi_value message = NULL;
    napi_value error = NULL;
    if (napi_create_string_utf8(env, "core lifecycle request failed", NAPI_AUTO_LENGTH, &message) == napi_ok &&
        napi_create_error(env, NULL, message, &error) == napi_ok) {
        (void)napi_reject_deferred(env, deferred, error);
    }
}

static void CompleteLifecycle(napi_env env, napi_status status, void *data)
{
    ClashicLifecycleWork *request = (ClashicLifecycleWork *)data;
    char text[21];
    napi_value result = NULL;
    size_t length = clashic_format_epoch(request->epoch, text);
    if (status == napi_ok && napi_create_string_utf8(env, text, length, &result) == napi_ok) {
        if (napi_resolve_deferred(env, request->deferred, result) != napi_ok) RejectLifecycle(env, request->deferred);
    } else {
        RejectLifecycle(env, request->deferred);
    }
    (void)napi_delete_async_work(env, request->work);
    free(request);
}

static napi_value QueueLifecycle(napi_env env, napi_callback_info info, int cancel)
{
    size_t argc = 1;
    napi_value unused = NULL;
    if (napi_get_cb_info(env, info, &argc, &unused, NULL, NULL) != napi_ok || argc != 0) {
        napi_throw_type_error(env, NULL, "lifecycle request takes no arguments");
        return NULL;
    }
    ClashicLifecycleWork *request = (ClashicLifecycleWork *)calloc(1, sizeof(*request));
    if (request == NULL) {
        napi_throw_error(env, NULL, "cannot allocate lifecycle request");
        return NULL;
    }
    request->cancel = cancel;
    napi_value promise = NULL;
    napi_value name = NULL;
    if (napi_create_promise(env, &request->deferred, &promise) != napi_ok ||
        napi_create_string_utf8(env, "clashic core lifecycle", NAPI_AUTO_LENGTH, &name) != napi_ok ||
        napi_create_async_work(env, NULL, name, ExecuteLifecycle, CompleteLifecycle, request, &request->work) != napi_ok ||
        napi_queue_async_work(env, request->work) != napi_ok) {
        if (request->work != NULL) (void)napi_delete_async_work(env, request->work);
        free(request);
        napi_throw_error(env, NULL, "cannot queue lifecycle request");
        return NULL;
    }
    return promise;
}

napi_value ClashicLifecycleEpochAsync(napi_env env, napi_callback_info info)
{
    return QueueLifecycle(env, info, 0);
}

napi_value ClashicCancelLifecycleAsync(napi_env env, napi_callback_info info)
{
    return QueueLifecycle(env, info, 1);
}
