#include <napi/native_api.h>
#include <stdint.h>
#include <stdlib.h>
#include "core_napi_epoch.h"
#include "core_tun_fd.h"
#include "core_worker.h"

/* ClashicStartTunAtEpoch consumes its descriptor on ALL paths. */
extern int ClashicStartTunAtEpoch(int fd, unsigned long long epoch);

typedef struct {
    napi_async_work work;
    napi_deferred deferred;
    int owned_fd;
    uint64_t epoch;
    int result;
} ClashicTunWork;

static void run_tun_start_on_worker(void *ctx)
{
    ClashicTunWork *request = (ClashicTunWork *)ctx;
    /* The Go ABI owns the duplicate from entry, including all errors. */
    int transferred_fd = request->owned_fd;
    request->owned_fd = -1;
    request->result = ClashicStartTunAtEpoch(transferred_fd, (unsigned long long)request->epoch);
}

static void ExecuteTunStart(napi_env env, void *data)
{
    (void)env;
    clashic_core_run_sync(run_tun_start_on_worker, data);
}

static void RejectTunStart(napi_env env, napi_deferred deferred)
{
    napi_value message = NULL, error = NULL;
    if (napi_create_string_utf8(env, "core TUN start result unavailable", NAPI_AUTO_LENGTH, &message) == napi_ok &&
        napi_create_error(env, NULL, message, &error) == napi_ok) {
        (void)napi_reject_deferred(env, deferred, error);
    }
}

static void CompleteTunStart(napi_env env, napi_status status, void *data)
{
    ClashicTunWork *request = (ClashicTunWork *)data;
    napi_value result = NULL;
    if (status == napi_ok && (request->result == 0 || request->result == 1) &&
        napi_create_int32(env, request->result, &result) == napi_ok) {
        if (napi_resolve_deferred(env, request->deferred, result) != napi_ok) RejectTunStart(env, request->deferred);
    } else {
        RejectTunStart(env, request->deferred);
    }
    if (request->owned_fd >= 0) clashic_tun_close_fd(request->owned_fd);
    (void)napi_delete_async_work(env, request->work);
    free(request);
}

/* Callers retain the original fd. A completion failure after the worker ran
 * gives no conclusion about TUN state; it requires core cleanup/reconciliation. */
napi_value ClashicTunStartAtEpochAsync(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value args[2] = { NULL, NULL };
    uint64_t epoch = 0;
    double raw_fd = -1;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc != 2 ||
        napi_get_value_double(env, args[0], &raw_fd) != napi_ok ||
        !(raw_fd >= 0 && raw_fd <= (double)INT32_MAX) || raw_fd != (double)(int32_t)raw_fd ||
        !clashic_napi_parse_epoch(env, args[1], &epoch)) {
        napi_throw_type_error(env, NULL, "invalid core TUN start arguments");
        return NULL;
    }
    ClashicTunWork *request = (ClashicTunWork *)calloc(1, sizeof(*request));
    if (request == NULL) {
        napi_throw_error(env, NULL, "cannot allocate core TUN request");
        return NULL;
    }
    int borrowed_fd = (int)raw_fd;
    int copy = clashic_tun_duplicate_fd(borrowed_fd);
    if (copy < 0 || copy == borrowed_fd) {
        free(request);
        napi_throw_error(env, NULL, "cannot duplicate core TUN descriptor");
        return NULL;
    }
    request->owned_fd = copy;
    request->epoch = epoch;
    napi_value promise = NULL, name = NULL;
    if (napi_create_promise(env, &request->deferred, &promise) != napi_ok ||
        napi_create_string_utf8(env, "clashic core TUN", NAPI_AUTO_LENGTH, &name) != napi_ok ||
        napi_create_async_work(env, NULL, name, ExecuteTunStart, CompleteTunStart, request, &request->work) != napi_ok ||
        napi_queue_async_work(env, request->work) != napi_ok) {
        if (request->work != NULL) (void)napi_delete_async_work(env, request->work);
        clashic_tun_close_fd(request->owned_fd);
        free(request);
        napi_throw_error(env, NULL, "cannot queue core TUN request");
        return NULL;
    }
    return promise;
}
