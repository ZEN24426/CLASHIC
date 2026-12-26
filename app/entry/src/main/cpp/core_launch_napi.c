#include <napi/native_api.h>
#include <hilog/log.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "core_napi_epoch.h"
#include "core_worker.h"

/* The core owns and frees its returned string through ClashicFree. */
extern char *ClashicLaunchAtEpoch(char *home, char *secret, unsigned long long epoch);
extern void ClashicFree(char *value);

#define CLASHIC_HOME "/data/storage/el2/base/haps/entry/files/clashic-core"
#define CLASHIC_SECRET_MAX 1024

typedef struct {
    napi_async_work work;
    napi_deferred deferred;
    char *home;
    size_t home_size;
    char *secret;
    size_t secret_size;
    uint64_t epoch;
    int result;
} ClashicLaunchWork;

static void wipe_and_free(char *p, size_t size)
{
    if (p == NULL) return;
    volatile unsigned char *bytes = (volatile unsigned char *)p;
    for (size_t i = 0; i < size + 1; ++i) bytes[i] = 0;
    free(p);
}

static void release_launch(ClashicLaunchWork *request)
{
    wipe_and_free(request->home, request->home_size);
    wipe_and_free(request->secret, request->secret_size);
    free(request);
}

/* NAPI string conversion is length checked and refuses embedded NUL. */
static char *read_launch_string(napi_env env, napi_value input, size_t limit, size_t *length)
{
    size_t size = 0, written = 0;
    if (napi_get_value_string_utf8(env, input, NULL, 0, &size) != napi_ok || size == 0 || size > limit) return NULL;
    char *text = (char *)calloc(size + 1, 1);
    if (text == NULL) return NULL;
    if (napi_get_value_string_utf8(env, input, text, size + 1, &written) != napi_ok || written != size ||
        memchr(text, '\0', size) != NULL) {
        wipe_and_free(text, size);
        return NULL;
    }
    *length = size;
    return text;
}

static void run_launch_on_worker(void *ctx)
{
    ClashicLaunchWork *request = (ClashicLaunchWork *)ctx;
    char *error = ClashicLaunchAtEpoch(request->home, request->secret, (unsigned long long)request->epoch);
    request->result = error != NULL && error[0] == '\0' ? 1 : 0;
    OH_LOG_Print(LOG_APP, LOG_ERROR, 0x0F0F, "ClashicLaunch", "result=%{public}d error=%{public}s",
        request->result, error == NULL ? "(null)" : error);
    if (error != NULL) ClashicFree(error);
}

static void ExecuteLaunch(napi_env env, void *data)
{
    (void)env;
    ClashicLaunchWork *request = (ClashicLaunchWork *)data;
    clashic_core_run_sync(run_launch_on_worker, request);
    /* Core may retain its own Go copies; these native inputs are no longer needed. */
    wipe_and_free(request->home, request->home_size); request->home = NULL;
    wipe_and_free(request->secret, request->secret_size); request->secret = NULL;
}

static void RejectLaunch(napi_env env, napi_deferred deferred)
{
    napi_value message = NULL, error = NULL;
    if (napi_create_string_utf8(env, "core launch result unavailable", NAPI_AUTO_LENGTH, &message) == napi_ok &&
        napi_create_error(env, NULL, message, &error) == napi_ok) {
        (void)napi_reject_deferred(env, deferred, error);
    }
}

static void CompleteLaunch(napi_env env, napi_status status, void *data)
{
    ClashicLaunchWork *request = (ClashicLaunchWork *)data;
    if (env != NULL) {
        napi_value result = NULL;
        if (status == napi_ok && napi_create_int32(env, request->result, &result) == napi_ok) {
            if (napi_resolve_deferred(env, request->deferred, result) != napi_ok) RejectLaunch(env, request->deferred);
        } else {
            RejectLaunch(env, request->deferred);
        }
        (void)napi_delete_async_work(env, request->work);
    }
    /* A null-env completion cannot settle JS; do not call APIs on that env.
       If the runtime never invokes completion, this cleanup is not guaranteed. */
    release_launch(request);
}

napi_value ClashicLaunchAtEpochAsync(napi_env env, napi_callback_info info)
{
    size_t argc = 3;
    napi_value args[3] = { NULL, NULL, NULL };
    uint64_t epoch = 0;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc != 3 ||
        !clashic_napi_parse_epoch(env, args[2], &epoch)) {
        napi_throw_type_error(env, NULL, "invalid core launch arguments");
        return NULL;
    }
    ClashicLaunchWork *request = (ClashicLaunchWork *)calloc(1, sizeof(*request));
    if (request == NULL) {
        napi_throw_error(env, NULL, "cannot allocate core launch request");
        return NULL;
    }
    request->epoch = epoch;
    request->home = read_launch_string(env, args[0], sizeof(CLASHIC_HOME) - 1, &request->home_size);
    if (request->home == NULL || strcmp(request->home, CLASHIC_HOME) != 0) {
        release_launch(request);
        napi_throw_type_error(env, NULL, "invalid core launch arguments");
        return NULL;
    }
    request->secret = read_launch_string(env, args[1], CLASHIC_SECRET_MAX, &request->secret_size);
    if (request->secret == NULL) {
        release_launch(request);
        napi_throw_type_error(env, NULL, "invalid core launch arguments");
        return NULL;
    }
    napi_value promise = NULL, name = NULL;
    if (napi_create_promise(env, &request->deferred, &promise) != napi_ok ||
        napi_create_string_utf8(env, "clashic core launch", NAPI_AUTO_LENGTH, &name) != napi_ok ||
        napi_create_async_work(env, NULL, name, ExecuteLaunch, CompleteLaunch, request, &request->work) != napi_ok ||
        napi_queue_async_work(env, request->work) != napi_ok) {
        if (request->work != NULL) (void)napi_delete_async_work(env, request->work);
        release_launch(request);
        napi_throw_error(env, NULL, "cannot queue core launch request");
        return NULL;
    }
    return promise;
}

