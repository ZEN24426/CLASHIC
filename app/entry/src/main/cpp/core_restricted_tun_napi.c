#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#ifndef CLASHIC_RESTRICTED_TUN_TEST
#include <napi/native_api.h>
#include <dlfcn.h>
#include "core_napi_epoch.h"
#include "core_tun_fd.h"
/* Link-time resolution; see clashic_core_sym.h. Unreferenced in host tests. */
extern int ClashicStartRestrictedTunAtEpoch(int, unsigned long long);
#endif
#include "clashic_core_sym.h"

typedef int (*RestrictedTunFn)(int, unsigned long long);
typedef struct { napi_async_work work; napi_deferred deferred; int owned_fd; uint64_t epoch; int result; } RestrictedTunWork;
static atomic_bool restricted_tun_busy = false;

static void ExecuteRestrictedTun(napi_env env, void *data) {
    (void)env;
    RestrictedTunWork *request = data;
    RestrictedTunFn start = CLASHIC_CORE_SYM(ClashicStartRestrictedTunAtEpoch,RestrictedTunFn);
    if (start == NULL) { request->result = 0; return; }
    /* Once called, the ABI consumes the duplicated descriptor on all paths. */
    int transferred = request->owned_fd;
    request->owned_fd = -1;
    request->result = start(transferred, (unsigned long long)request->epoch);
}
static void RejectRestrictedTun(napi_env env, napi_deferred deferred) {
    napi_value message = NULL, error = NULL;
    if (napi_create_string_utf8(env, "restricted TUN unavailable", NAPI_AUTO_LENGTH, &message) == napi_ok &&
        napi_create_error(env, NULL, message, &error) == napi_ok) (void)napi_reject_deferred(env, deferred, error);
}
static void CompleteRestrictedTun(napi_env env, napi_status status, void *data) {
    RestrictedTunWork *request = data;
    if (env != NULL) {
        napi_value result = NULL;
        if (status == napi_ok && (request->result == 0 || request->result == 1) &&
            napi_create_int32(env, request->result, &result) == napi_ok) {
            if (napi_resolve_deferred(env, request->deferred, result) != napi_ok) RejectRestrictedTun(env, request->deferred);
        } else RejectRestrictedTun(env, request->deferred);
        (void)napi_delete_async_work(env, request->work);
    }
    if (request->owned_fd >= 0) clashic_tun_close_fd(request->owned_fd);
    free(request);
    atomic_store(&restricted_tun_busy, false);
}
napi_value ClashicRestrictedTunStartAtEpochAsync(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = { NULL, NULL }; uint64_t epoch = 0; double raw_fd = -1;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc != 2 ||
        napi_get_value_double(env, args[0], &raw_fd) != napi_ok || !(raw_fd >= 0 && raw_fd <= (double)INT32_MAX) ||
        raw_fd != (double)(int32_t)raw_fd || !clashic_napi_parse_epoch(env, args[1], &epoch)) {
        napi_throw_type_error(env, NULL, "invalid restricted TUN arguments"); return NULL;
    }
    bool expected = false;
    if (!atomic_compare_exchange_strong(&restricted_tun_busy, &expected, true)) {
        napi_throw_error(env, NULL, "restricted TUN unavailable"); return NULL;
    }
    RestrictedTunWork *request = calloc(1, sizeof(*request));
    if (request == NULL) { atomic_store(&restricted_tun_busy, false); napi_throw_error(env, NULL, "restricted TUN unavailable"); return NULL; }
    int borrowed = (int)raw_fd; int copy = clashic_tun_duplicate_fd(borrowed);
    if (copy < 0 || copy == borrowed) {
        free(request); atomic_store(&restricted_tun_busy, false); napi_throw_error(env, NULL, "restricted TUN unavailable"); return NULL;
    }
    request->owned_fd = copy; request->epoch = epoch;
    napi_value promise = NULL, name = NULL;
    if (napi_create_promise(env, &request->deferred, &promise) != napi_ok ||
        napi_create_string_utf8(env, "clashic restricted TUN", NAPI_AUTO_LENGTH, &name) != napi_ok ||
        napi_create_async_work(env, NULL, name, ExecuteRestrictedTun, CompleteRestrictedTun, request, &request->work) != napi_ok ||
        napi_queue_async_work(env, request->work) != napi_ok) {
        if (request->work != NULL) (void)napi_delete_async_work(env, request->work);
        clashic_tun_close_fd(request->owned_fd); free(request); atomic_store(&restricted_tun_busy, false);
        napi_throw_error(env, NULL, "restricted TUN unavailable"); return NULL;
    }
    return promise;
}
