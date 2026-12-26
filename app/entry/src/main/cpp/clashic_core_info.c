#include <napi/native_api.h>
#include <dlfcn.h>
#include <stdlib.h>
#include <unistd.h>
#include "libclashic_core.h"

napi_value ClashicStopCheckedAsync(napi_env env, napi_callback_info info);
napi_value ClashicLifecycleEpochAsync(napi_env env, napi_callback_info info);
napi_value ClashicCancelLifecycleAsync(napi_env env, napi_callback_info info);
napi_value ClashicTunStartAtEpochAsync(napi_env env, napi_callback_info info);
napi_value ClashicRestrictedTunStartAtEpochAsync(napi_env env, napi_callback_info info);
napi_value ClashicLaunchAtEpochAsync(napi_env env, napi_callback_info info);
napi_value ClashicBundleAtEpochAsync(napi_env env, napi_callback_info info);
napi_value ClashicResourcePlanAsync(napi_env env, napi_callback_info info);
napi_value ClashicFetchProtectedRuleAsync(napi_env env, napi_callback_info info);
napi_value ClashicCancelProtectedRuleFetchAsync(napi_env env, napi_callback_info info);
napi_value ClashicCheckHealthAtEpochAsync(napi_env env, napi_callback_info info);
napi_value ClashicCancelHealthAtEpochAsync(napi_env env, napi_callback_info info);
napi_value ClashicSetDisabledNodesAtEpochAsync(napi_env env, napi_callback_info info);
napi_value ClashicNodeRuntimeAtEpochAsync(napi_env env, napi_callback_info info);

/* The metadata function does not start the core or a VPN. Loading the shared Go
 * runtime itself still runs Go package initializers and requires device QA. */
static napi_value CoreGoVersion(napi_env env, napi_callback_info info)
{
    (void)info;
    char *version = ClashicCoreRuntimeVersion();
    if (version == NULL) {
        napi_throw_error(env, NULL, "Core runtime version unavailable");
        return NULL;
    }
    napi_value result = NULL;
    napi_status status = napi_create_string_utf8(env, version, NAPI_AUTO_LENGTH, &result);
    ClashicFree(version);
    if (status != napi_ok) {
        napi_throw_error(env, NULL, "Could not create runtime version string");
        return NULL;
    }
    return result;
}

static napi_value Init(napi_env env, napi_value exports)
{
    napi_property_descriptor methods[] = {
        {"goRuntimeVersion", NULL, CoreGoVersion, NULL, NULL, NULL, napi_default, NULL},
        {"stopCheckedAsync", NULL, ClashicStopCheckedAsync, NULL, NULL, NULL, napi_default, NULL},
        {"lifecycleEpochAsync", NULL, ClashicLifecycleEpochAsync, NULL, NULL, NULL, napi_default, NULL},
        {"cancelLifecycleAsync", NULL, ClashicCancelLifecycleAsync, NULL, NULL, NULL, napi_default, NULL},
        {"startTunAtEpochAsync", NULL, ClashicTunStartAtEpochAsync, NULL, NULL, NULL, napi_default, NULL},
        {"startRestrictedTunAtEpochAsync", NULL, ClashicRestrictedTunStartAtEpochAsync, NULL, NULL, NULL, napi_default, NULL},
        {"launchAtEpochAsync", NULL, ClashicLaunchAtEpochAsync, NULL, NULL, NULL, napi_default, NULL},
        {"launchBundleAtEpochAsync", NULL, ClashicBundleAtEpochAsync, NULL, NULL, NULL, napi_default, NULL},
        {"planRuleResourcesAsync", NULL, ClashicResourcePlanAsync, NULL, NULL, NULL, napi_default, NULL},
        {"fetchProtectedRuleAsync", NULL, ClashicFetchProtectedRuleAsync, NULL, NULL, NULL, napi_default, NULL},
        {"cancelProtectedRuleFetchAsync", NULL, ClashicCancelProtectedRuleFetchAsync, NULL, NULL, NULL, napi_default, NULL},
        {"checkHealthAtEpochAsync", NULL, ClashicCheckHealthAtEpochAsync, NULL, NULL, NULL, napi_default, NULL},
        {"cancelHealthAtEpochAsync", NULL, ClashicCancelHealthAtEpochAsync, NULL, NULL, NULL, napi_default, NULL},
        {"setDisabledNodesAtEpochAsync", NULL, ClashicSetDisabledNodesAtEpochAsync, NULL, NULL, NULL, napi_default, NULL},
        {"nodeRuntimeAtEpochAsync", NULL, ClashicNodeRuntimeAtEpochAsync, NULL, NULL, NULL, napi_default, NULL},
    };
    if (napi_define_properties(env, exports, sizeof(methods) / sizeof(methods[0]), methods) != napi_ok) return NULL;
    return exports;
}

static napi_module module = {
    .nm_version = 1,
    .nm_register_func = Init,
    .nm_modname = "clashic_core_info",
};

/* The Cangjie runtime has to be initialized before the first exported kernel
 * call, including from the VPN extension process where only this NAPI library
 * is loaded. The environment marker keeps a second bridge in the same process
 * from re-running the package initializers. */
static void InitCangjieKernel(void)
{
    if (getenv("CLASHIC_CJ_READY") != NULL) return;
    void *rt = dlopen("libcangjie-runtime.so", RTLD_NOW | RTLD_GLOBAL);
    if (rt == NULL) return;
    typedef int (*InitFn)(const void *);
    typedef int (*LoadInitFn)(const char *);
    /* HarmonyOS stores the system CA bundle at /etc/ssl/certs/cacert.pem,
     * whereas OpenSSL defaults to /etc/ssl/cert.pem. Point SSL_CERT_FILE at the
     * system bundle before any TLS/DoH handshake runs. */
    if (getenv("SSL_CERT_FILE") == NULL && access("/etc/ssl/certs/cacert.pem", R_OK) == 0) {
        setenv("SSL_CERT_FILE", "/etc/ssl/certs/cacert.pem", 1);
    }
    /* 默认堆上限过小（大文件传输会 OOM）；启动前设定，不覆盖用户显式值。 */
    if (getenv("cjHeapSize") == NULL) setenv("cjHeapSize", "1gb", 1);
    InitFn init = (InitFn)dlsym(rt, "InitCJRuntime");
    LoadInitFn loadInit = (LoadInitFn)dlsym(rt, "LoadCJLibraryWithInit");
    static unsigned char param[4096];
    int initRet = init == NULL ? -1 : init(param);
    if (initRet == 0 && loadInit != NULL && loadInit("libclashic_core.so") == 0) {
        setenv("CLASHIC_CJ_READY", "1", 1);
    }
}

__attribute__((constructor)) void RegisterClashicCoreInfo(void)
{
    InitCangjieKernel();
    napi_module_register(&module);
}




