#include <napi/native_api.h>
#include <stdint.h>
#include <stdlib.h>
#include "core_napi_epoch.h"
#include "core_worker.h"

/* The checked ABI must be built from the matching pinned core source. */
extern int ClashicStopChecked(unsigned long long epoch, unsigned int timeoutMs);

typedef struct {
    napi_async_work work;
    napi_deferred deferred;
    uint64_t epoch;
    uint32_t timeout_ms;
    int result;
} ClashicStopWork;

static void run_stop_on_worker(void *ctx)
{
    ClashicStopWork *request = (ClashicStopWork *)ctx;
    request->result = ClashicStopChecked((unsigned long long)request->epoch, request->timeout_ms);
}

static void ExecuteStop(napi_env env, void *data)
{
    (void)env;
    clashic_core_run_sync(run_stop_on_worker, data);
}

static void RejectStop(napi_env env, napi_deferred deferred)
{
    napi_value message = NULL;
    napi_value error = NULL;
    if (napi_create_string_utf8(env, "checked core stop failed", NAPI_AUTO_LENGTH, &message) == napi_ok &&
        napi_create_error(env, NULL, message, &error) == napi_ok) {
        (void)napi_reject_deferred(env, deferred, error);
    }
}

static void CompleteStop(napi_env env, napi_status status, void *data)
{
    ClashicStopWork *request = (ClashicStopWork *)data;
    napi_value result = NULL;
    if (status == napi_ok && napi_create_int32(env, request->result, &result) == napi_ok) {
        if (napi_resolve_deferred(env, request->deferred, result) != napi_ok) RejectStop(env, request->deferred);
    } else {
        RejectStop(env, request->deferred);
    }
    (void)napi_delete_async_work(env, request->work);
    free(request);
}

/* Never invoke this while a VPN session is active until the whole data path is verified. */
napi_value ClashicStopCheckedAsync(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value args[2] = { NULL, NULL };
    uint64_t epoch = 0;
    double timeout = 0;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc != 2 ||
        !clashic_napi_parse_epoch(env, args[0], &epoch) ||
        napi_get_value_double(env, args[1], &timeout) != napi_ok || !(timeout >= 1 && timeout <= 60000) ||
        timeout != (double)(uint32_t)timeout) {
        napi_throw_type_error(env, NULL, "invalid checked stop arguments");
        return NULL;
    }
    ClashicStopWork *request = (ClashicStopWork *)calloc(1, sizeof(*request));
    if (request == NULL) {
        napi_throw_error(env, NULL, "cannot allocate checked stop request");
        return NULL;
    }
    request->epoch = epoch;
    request->timeout_ms = (uint32_t)timeout;
    napi_value promise = NULL;
    napi_value name = NULL;
    if (napi_create_promise(env, &request->deferred, &promise) != napi_ok ||
        napi_create_string_utf8(env, "clashic checked stop", NAPI_AUTO_LENGTH, &name) != napi_ok ||
        napi_create_async_work(env, NULL, name, ExecuteStop, CompleteStop, request, &request->work) != napi_ok ||
        napi_queue_async_work(env, request->work) != napi_ok) {
        if (request->work != NULL) (void)napi_delete_async_work(env, request->work);
        free(request);
        napi_throw_error(env, NULL, "cannot queue checked core stop");
        return NULL;
    }
    return promise;
}
