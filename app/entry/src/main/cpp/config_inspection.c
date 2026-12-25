#if !defined(CLASHIC_SUMMARY_TEST) && !defined(CLASHIC_COMPLETION_TEST)
#include <napi/native_api.h>
#include <dlfcn.h>
#include <hilog/log.h>
#include "clashic_vault_lock.h"
#include "clashic_vault_temp.h"
#include <unistd.h>
#endif
#include <stdbool.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAX_INPUT (256u * 1024u)
#define MAX_SUMMARY 512u

#ifndef CLASHIC_SUMMARY_TEST
typedef struct {
    napi_async_work work;
    napi_deferred deferred;
    uint8_t *input;
    size_t length;
    char result[MAX_SUMMARY];
    int ok;
} ConfigWork;

/* One request per process: don't allow an unbounded queue of copied inputs. */
static atomic_flag busy = ATOMIC_FLAG_INIT;

/* Shared by summary and name extraction: no parallel core calls. */
bool ClashicInspectionAcquire(void) { return !atomic_flag_test_and_set_explicit(&busy, memory_order_acquire); }
void ClashicInspectionRelease(void) { atomic_flag_clear_explicit(&busy, memory_order_release); }

static void erase(void *data, size_t size)
{
    volatile uint8_t *bytes = (volatile uint8_t *)data;
    while (size-- > 0) *bytes++ = 0;
}
#endif

/* Fixed numeric categories only. Never copy native parser strings to JS.
 * values[70] is the health group index: -1 when the document has no controlled
 * group, otherwise the UTF-8-byte-ordered index the health entry resolves. It
 * is only reported for a complete structural result, and only when the group
 * type counts prove such a group exists. */
static int safe_result(int code, const int values[71], char output[MAX_SUMMARY])
{
    if (values == NULL || code < 0 || code > 7) return 0;
    for (int i = 0; i < 70; i++) if (values[i] < 0 || values[i] > 10000) return 0;
    if (values[70] < -1 || values[70] > 255) return 0;
    int health = code == 7 ? values[70] : -1;
    if (health >= 0 && values[28] + values[29] < 1) return 0;
    if (values[3] > values[0]) return 0;
    if (values[7] + values[8] + values[9] + values[10] != values[5] ||
        values[11] + values[12] + values[13] + values[14] != values[5] ||
        values[15] + values[16] + values[17] + values[18] != values[5] ||
        values[20] > values[19] || values[21] > values[19] || values[23] > values[5] ||
        values[24] + values[25] + values[26] != values[7] ||
        values[27] + values[28] + values[29] + values[30] + values[31] != values[1]) return 0;
    int rule_total = 0;
    for (int i = 32; i < 70; i++) rule_total += values[i];
    if (rule_total != values[2]) return 0;
    int written = snprintf(output, MAX_SUMMARY, "{\"code\":%d,\"counts\":[", code);
    if (written <= 0 || (size_t)written >= MAX_SUMMARY) return 0;
    size_t used = (size_t)written;
    for (int i = 0; i < 70; i++) {
        written = snprintf(output + used, MAX_SUMMARY - used, "%s%d", i ? "," : "", values[i]);
        if (written <= 0 || (size_t)written >= MAX_SUMMARY - used) return 0;
        used += (size_t)written;
    }
    written = snprintf(output + used, MAX_SUMMARY - used, "],\"health\":%d}", health);
    return written > 0 && (size_t)written < MAX_SUMMARY - used;
}
#ifndef CLASHIC_SUMMARY_TEST
#ifndef CLASHIC_COMPLETION_TEST
/* Resolve the same signed core used by the app, on demand. It remains loaded:
 * unloading an active Go shared runtime is unsafe. The in-flight guard keeps
 * every core call single-flight, so only one worker initializes it. */
/* Cangjie runtime must be initialized and the kernel library registered with
 * its loader before any exported Cangjie function is called from this thread. */
static int cangjieRuntimeReady(void)
{
    static int state;
    static unsigned char param[4096];
    if (state != 0) return state;
    if (getenv("CLASHIC_CJ_READY") != NULL) { state = 1; return state; }
    void *rt = dlopen("libcangjie-runtime.so", RTLD_NOW | RTLD_GLOBAL);
    if (rt == NULL) {
        OH_LOG_Print(LOG_APP, LOG_INFO, 0x0F0F, "ClashicInspect", "runtime dlopen failed: %{public}s", dlerror());
        state = -1;
        return state;
    }
    typedef int (*InitFn)(const void *);
    typedef int (*LoadInitFn)(const char *);
    /* 默认堆上限过小（大文件传输会 OOM）；启动前设定，不覆盖用户显式值。 */
    if (getenv("cjHeapSize") == NULL) setenv("cjHeapSize", "1gb", 1);
    InitFn init = (InitFn)dlsym(rt, "InitCJRuntime");
    LoadInitFn loadInit = (LoadInitFn)dlsym(rt, "LoadCJLibraryWithInit");
    int initRet = init == NULL ? -100 : init(param);
    int loadRet = loadInit == NULL ? -101 : loadInit("libclashic_core.so");
    OH_LOG_Print(LOG_APP, LOG_INFO, 0x0F0F, "ClashicInspect",
        "runtime init=%{public}d load=%{public}d", initRet, loadRet);
    state = (initRet == 0 || initRet == 1) && loadRet == 0 ? 1 : -1;
    if (state == 1) setenv("CLASHIC_CJ_READY", "1", 1);
    return state;
}

static void *coreLibrary(void)
{
    static void *core;
    if (core == NULL) {
        if (cangjieRuntimeReady() == 1) core = dlopen("libclashic_core.so", RTLD_NOW | RTLD_LOCAL);
    }
    return core;
}

static void Execute(napi_env env, void *data)
{
    (void)env;
    ConfigWork *w = (ConfigWork *)data;
    int values[71] = {0};
    void *lib = coreLibrary();
    typedef int (*InspectFn)(void *, int, int *);
    InspectFn inspect = lib == NULL ? NULL : (InspectFn)dlsym(lib, "ClashicConfigInspect");
    int code = -1;
    if (inspect != NULL) {
        code = inspect(w->input, (int)w->length, values);
        w->ok = safe_result(code, values, w->result);
    }
    const char *derr = lib == NULL ? dlerror() : NULL;
    OH_LOG_Print(LOG_APP, LOG_INFO, 0x0F0F, "ClashicInspect",
        "lib=%{public}s inspect=%{public}s code=%{public}d ok=%{public}d err=%{public}s", lib == NULL ? "no" : "yes",
        inspect == NULL ? "no" : "yes", code, w->ok, derr == NULL ? "-" : derr);
    erase(w->input, w->length);
}
#endif

static void Reject(napi_env env, napi_deferred deferred)
{
    napi_value message = NULL, error = NULL;
    if (napi_create_string_utf8(env, "configuration check unavailable", NAPI_AUTO_LENGTH, &message) == napi_ok &&
        napi_create_error(env, NULL, message, &error) == napi_ok) (void)napi_reject_deferred(env, deferred, error);
}

static void Complete(napi_env env, napi_status status, void *data)
{
    ConfigWork *w = (ConfigWork *)data;
    napi_value result = NULL;
    /* Execute has ended, so release before resolving: promise continuations may
     * enqueue the next request during resolution. Each work item owns its data. */
    atomic_flag_clear_explicit(&busy, memory_order_release);
    if (env != NULL) {
        if (status == napi_ok && w->ok &&
            napi_create_string_utf8(env, w->result, NAPI_AUTO_LENGTH, &result) == napi_ok) {
            if (napi_resolve_deferred(env, w->deferred, result) != napi_ok) Reject(env, w->deferred);
        } else {
            Reject(env, w->deferred);
        }
        if (w->work != NULL) (void)napi_delete_async_work(env, w->work);
    }
    if (w->input != NULL) { erase(w->input, w->length); free(w->input); }
    erase(w, sizeof(*w));
    free(w);
}

#ifndef CLASHIC_COMPLETION_TEST
static napi_value Check(napi_env env, napi_callback_info info)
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
    if (!ClashicInspectionAcquire()) {
        napi_throw_error(env, NULL, "configuration check busy");
        return NULL;
    }
    ConfigWork *w = (ConfigWork *)calloc(1, sizeof(*w));
    if (w != NULL) {
        w->input = (uint8_t *)malloc(length);
        w->length = length;
    }
    if (w == NULL || w->input == NULL) {
        if (w != NULL) free(w);
        atomic_flag_clear_explicit(&busy, memory_order_release);
        napi_throw_error(env, NULL, "configuration check unavailable");
        return NULL;
    }
    /* Copy while the ArrayBuffer is still available on the JS thread. */
    memcpy(w->input, source, length);
    if (napi_create_promise(env, &w->deferred, &promise) != napi_ok ||
        napi_create_string_utf8(env, "offline configuration check", NAPI_AUTO_LENGTH, &name) != napi_ok ||
        napi_create_async_work(env, NULL, name, Execute, Complete, w, &w->work) != napi_ok ||
        napi_queue_async_work(env, w->work) != napi_ok) {
        if (w->work != NULL) (void)napi_delete_async_work(env, w->work);
        erase(w->input, w->length); free(w->input); erase(w, sizeof(*w)); free(w);
        atomic_flag_clear_explicit(&busy, memory_order_release);
        napi_throw_error(env, NULL, "configuration check unavailable");
        return NULL;
    }
    return promise;
}

static napi_value VaultLockAcquire(napi_env env, napi_callback_info info)
{
    napi_value arg = NULL, result = NULL;
    size_t argc = 1, length = 0, copied = 0;
    char path[4097] = {0};
    int code = CLASHIC_VAULT_LOCK_ERROR;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) == napi_ok && argc == 1 &&
        napi_get_value_string_utf8(env, arg, NULL, 0, &length) == napi_ok && length > 0 && length <= 4096 &&
        napi_get_value_string_utf8(env, arg, path, sizeof(path), &copied) == napi_ok && copied == length && strlen(path) == length) {
        code = clashic_vault_lock_acquire(path);
    }
    erase(path, sizeof(path));
    if (napi_create_int32(env, code, &result) != napi_ok) return NULL;
    return result;
}

static napi_value VaultLockRelease(napi_env env, napi_callback_info info)
{
    (void)info;
    napi_value result = NULL;
    if (napi_create_int32(env, clashic_vault_lock_release(), &result) != napi_ok) return NULL;
    return result;
}

static napi_value VaultTempCreate(napi_env env, napi_callback_info info)
{
    napi_value args[3] = { NULL, NULL, NULL }, result = NULL;
    size_t argc = 3, path_len = 0, name_len = 0, token_len = 0, copied = 0;
    char path[4097] = {0}, name[8] = {0}, token[33] = {0};
    int fd = -1;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) == napi_ok && argc == 3 &&
        napi_get_value_string_utf8(env, args[0], NULL, 0, &path_len) == napi_ok && path_len > 0 && path_len <= 4096 &&
        napi_get_value_string_utf8(env, args[1], NULL, 0, &name_len) == napi_ok && name_len > 0 && name_len < sizeof(name) &&
        napi_get_value_string_utf8(env, args[2], NULL, 0, &token_len) == napi_ok && token_len == 32 &&
        napi_get_value_string_utf8(env, args[0], path, sizeof(path), &copied) == napi_ok && copied == path_len && strlen(path) == path_len &&
        napi_get_value_string_utf8(env, args[1], name, sizeof(name), &copied) == napi_ok && copied == name_len && strlen(name) == name_len &&
        napi_get_value_string_utf8(env, args[2], token, sizeof(token), &copied) == napi_ok && copied == token_len && strlen(token) == token_len) {
        fd = clashic_vault_create_temp(path, name, token);
    }
    erase(path, sizeof(path));
    erase(name, sizeof(name));
    erase(token, sizeof(token));
    if (napi_create_int32(env, fd, &result) != napi_ok) {
        if (fd >= 0) (void)close(fd);
        return NULL;
    }
    return result;
}

extern napi_value ClashicNodeNamesAsync(napi_env env, napi_callback_info info);

static napi_value Init(napi_env env, napi_value exports)
{
    napi_property_descriptor methods[] = {
        { "check", NULL, Check, NULL, NULL, NULL, napi_default, NULL },
        { "getNodeNames", NULL, ClashicNodeNamesAsync, NULL, NULL, NULL, napi_default, NULL },
        { "tryVaultLock", NULL, VaultLockAcquire, NULL, NULL, NULL, napi_default, NULL },
        { "releaseVaultLock", NULL, VaultLockRelease, NULL, NULL, NULL, napi_default, NULL },
        { "createVaultTemp", NULL, VaultTempCreate, NULL, NULL, NULL, napi_default, NULL }
    };
    return napi_define_properties(env, exports, sizeof(methods) / sizeof(methods[0]), methods) == napi_ok ? exports : NULL;
}
static napi_module module = { .nm_version = 1, .nm_register_func = Init, .nm_modname = "clashic_config_inspection" };
__attribute__((constructor)) void RegisterProbe(void) { napi_module_register(&module); }
#endif
#endif


