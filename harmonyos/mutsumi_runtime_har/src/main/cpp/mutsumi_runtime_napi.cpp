#include <napi/native_api.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#if defined(__GLIBC__)
#include <malloc.h>
#endif

#include "mutsumi_embed.h"

namespace {

using CreateFn = int64_t (*)(const mutsumi_options_t*);
using StartFn = int32_t (*)(int64_t, const char*, uint32_t, int64_t);
using ReloadFn = int32_t (*)(int64_t, const char*, uint32_t, int64_t);
using StopFn = int32_t (*)(int64_t, int64_t, int32_t);
using DestroyFn = void (*)(int64_t);
using AttachTunFn = int32_t (*)(int64_t, int32_t, int32_t, int64_t);
using PushPacketFn = int32_t (*)(int64_t, const uint8_t*, uint32_t);
using NetworkChangedFn = int32_t (*)(int64_t);
using StatusJsonFn = char* (*)(int64_t);
using FreeStrFn = void (*)(char*);
using SetDnsServersFn = int32_t (*)(const char*);
using OptionalShrinkFn = int64_t (*)(int32_t);

struct Api {
    void* core_dl = nullptr;
    CreateFn create = nullptr;
    StartFn start = nullptr;
    ReloadFn reload = nullptr;
    StopFn stop = nullptr;
    DestroyFn destroy = nullptr;
    AttachTunFn attach_tun_fd = nullptr;
    PushPacketFn push_packet = nullptr;
    NetworkChangedFn on_network_changed = nullptr;
    StatusJsonFn status_json = nullptr;
    FreeStrFn free_str = nullptr;
    SetDnsServersFn set_dns_servers = nullptr;
    OptionalShrinkFn optional_shrink = nullptr;
    bool ready = false;
};

pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER;
Api g_api;

bool ensureApiLocked()
{
    if (g_api.ready) {
        return true;
    }
    if (getenv("CLASHIC_CJ_READY") == nullptr) {
        void* rt = dlopen("libcangjie-runtime.so", RTLD_NOW | RTLD_GLOBAL);
        if (rt == nullptr) {
            return false;
        }
        using InitFn = int (*)(const void*);
        using LoadInitFn = int (*)(const char*);
        if (getenv("cjHeapSize") == nullptr) {
            setenv("cjHeapSize", "1gb", 1);
        }
        InitFn init = reinterpret_cast<InitFn>(dlsym(rt, "InitCJRuntime"));
        LoadInitFn loadInit = reinterpret_cast<LoadInitFn>(dlsym(rt, "LoadCJLibraryWithInit"));
        if (init == nullptr || loadInit == nullptr) {
            return false;
        }
        static unsigned char param[4096];
        if (init(param) != 0 || loadInit("libclashic_core.so") != 0) {
            return false;
        }
        setenv("CLASHIC_CJ_READY", "1", 1);
    }
    if (g_api.core_dl == nullptr) {
        g_api.core_dl = dlopen("libclashic_core.so", RTLD_NOW | RTLD_GLOBAL);
        if (g_api.core_dl == nullptr) {
            return false;
        }
    }
    g_api.create = reinterpret_cast<CreateFn>(dlsym(g_api.core_dl, "mutsumi_cj_create"));
    g_api.start = reinterpret_cast<StartFn>(dlsym(g_api.core_dl, "mutsumi_cj_start"));
    g_api.reload = reinterpret_cast<ReloadFn>(dlsym(g_api.core_dl, "mutsumi_cj_reload"));
    g_api.stop = reinterpret_cast<StopFn>(dlsym(g_api.core_dl, "mutsumi_cj_stop"));
    g_api.destroy = reinterpret_cast<DestroyFn>(dlsym(g_api.core_dl, "mutsumi_cj_destroy"));
    g_api.attach_tun_fd = reinterpret_cast<AttachTunFn>(dlsym(g_api.core_dl, "mutsumi_cj_attach_tun_fd"));
    g_api.push_packet = reinterpret_cast<PushPacketFn>(dlsym(g_api.core_dl, "mutsumi_cj_push_packet"));
    g_api.on_network_changed =
        reinterpret_cast<NetworkChangedFn>(dlsym(g_api.core_dl, "mutsumi_cj_on_network_changed"));
    g_api.status_json = reinterpret_cast<StatusJsonFn>(dlsym(g_api.core_dl, "mutsumi_cj_status_json"));
    g_api.free_str = reinterpret_cast<FreeStrFn>(dlsym(g_api.core_dl, "mutsumi_cj_free_str"));
    g_api.set_dns_servers = reinterpret_cast<SetDnsServersFn>(dlsym(g_api.core_dl, "mutsumi_cj_set_dns_servers"));
    g_api.optional_shrink = reinterpret_cast<OptionalShrinkFn>(dlsym(g_api.core_dl, "mutsumi_cj_shrink_memory"));
    if (g_api.create == nullptr || g_api.start == nullptr || g_api.reload == nullptr ||
        g_api.stop == nullptr || g_api.destroy == nullptr || g_api.attach_tun_fd == nullptr ||
        g_api.push_packet == nullptr || g_api.on_network_changed == nullptr ||
        g_api.status_json == nullptr || g_api.free_str == nullptr) {
        return false;
    }
    g_api.ready = true;
    return true;
}

bool ensureApi()
{
    pthread_mutex_lock(&g_mu);
    bool ok = ensureApiLocked();
    pthread_mutex_unlock(&g_mu);
    return ok;
}

bool getStringArg(napi_env env, napi_value value, std::string& out)
{
    size_t len = 0;
    if (napi_get_value_string_utf8(env, value, nullptr, 0, &len) != napi_ok) {
        return false;
    }
    std::string tmp(len + 1, '\0');
    size_t written = 0;
    if (napi_get_value_string_utf8(env, value, &tmp[0], tmp.size(), &written) != napi_ok) {
        return false;
    }
    if (written != len) {
        return false;
    }
    tmp.resize(len);
    out = tmp;
    return true;
}

bool getI64Arg(napi_env env, napi_value value, int64_t& out)
{
    return napi_get_value_int64(env, value, &out) == napi_ok;
}

bool getBoolArg(napi_env env, napi_value value, bool& out)
{
    bool v = false;
    if (napi_get_value_bool(env, value, &v) != napi_ok) {
        return false;
    }
    out = v;
    return true;
}

napi_value makeInt(napi_env env, int64_t v)
{
    napi_value out = nullptr;
    napi_create_int64(env, v, &out);
    return out;
}

napi_value makeString(napi_env env, const std::string& s)
{
    napi_value out = nullptr;
    napi_create_string_utf8(env, s.c_str(), s.size(), &out);
    return out;
}

napi_value createSession(napi_env env, napi_callback_info info)
{
    size_t argc = 3;
    napi_value argv[3] = {nullptr, nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string home;
    bool low_memory = false;
    bool lenient = false;
    if (argc > 0) {
        getStringArg(env, argv[0], home);
    }
    if (argc > 1) {
        getBoolArg(env, argv[1], low_memory);
    }
    if (argc > 2) {
        getBoolArg(env, argv[2], lenient);
    }
    if (!ensureApi()) {
        return makeInt(env, -1);
    }
    mutsumi_options_t opts;
    memset(&opts, 0, sizeof(opts));
    opts.abi_version = MUTSUMI_EMBED_ABI_VERSION;
    opts.home_dir = home.empty() ? nullptr : home.c_str();
    opts.low_memory = low_memory ? 1 : 0;
    opts.lenient_mode = lenient ? 1 : 0;
    return makeInt(env, g_api.create(&opts));
}

napi_value startOrReload(napi_env env, napi_callback_info info, bool is_reload)
{
    size_t argc = 3;
    napi_value argv[3] = {nullptr, nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int64_t id = -1;
    int64_t epoch = 0;
    std::string text;
    if (argc < 3 || !getI64Arg(env, argv[0], id) || !getStringArg(env, argv[1], text) ||
        !getI64Arg(env, argv[2], epoch)) {
        return makeInt(env, -1);
    }
    if (!ensureApi()) {
        return makeInt(env, -1);
    }
    uint32_t len = static_cast<uint32_t>(text.size());
    int32_t rc = is_reload ? g_api.reload(id, text.data(), len, epoch)
                           : g_api.start(id, text.data(), len, epoch);
    return makeInt(env, rc);
}

napi_value start(napi_env env, napi_callback_info info)
{
    return startOrReload(env, info, false);
}

napi_value reload(napi_env env, napi_callback_info info)
{
    return startOrReload(env, info, true);
}

napi_value stop(napi_env env, napi_callback_info info)
{
    size_t argc = 3;
    napi_value argv[3] = {nullptr, nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int64_t id = -1;
    int64_t epoch = 0;
    int64_t timeout_ms = 2000;
    if (argc < 2 || !getI64Arg(env, argv[0], id) || !getI64Arg(env, argv[1], epoch)) {
        return makeInt(env, -1);
    }
    if (argc > 2) {
        getI64Arg(env, argv[2], timeout_ms);
    }
    if (!ensureApi()) {
        return makeInt(env, -1);
    }
    return makeInt(env, g_api.stop(id, epoch, static_cast<int32_t>(timeout_ms)));
}

napi_value destroy(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int64_t id = -1;
    if (argc > 0 && getI64Arg(env, argv[0], id) && ensureApi()) {
        g_api.destroy(id);
    }
    return makeInt(env, 0);
}

napi_value attachTunFd(napi_env env, napi_callback_info info)
{
    size_t argc = 4;
    napi_value argv[4] = {nullptr, nullptr, nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int64_t id = -1;
    int64_t fd = -1;
    int64_t mtu = 0;
    int64_t epoch = 0;
    if (argc < 4 || !getI64Arg(env, argv[0], id) || !getI64Arg(env, argv[1], fd) ||
        !getI64Arg(env, argv[2], mtu) || !getI64Arg(env, argv[3], epoch)) {
        return makeInt(env, -1);
    }
    if (!ensureApi()) {
        return makeInt(env, -1);
    }
    return makeInt(env, g_api.attach_tun_fd(id, static_cast<int32_t>(fd), static_cast<int32_t>(mtu), epoch));
}

napi_value onNetworkChanged(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int64_t id = -1;
    if (argc < 1 || !getI64Arg(env, argv[0], id) || !ensureApi()) {
        return makeInt(env, -1);
    }
    return makeInt(env, g_api.on_network_changed(id));
}

napi_value statusJson(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int64_t id = -1;
    if (argc < 1 || !getI64Arg(env, argv[0], id) || !ensureApi()) {
        return makeString(env, "{\"state\":\"error\",\"code\":1099,\"message\":\"native core unavailable\"}");
    }
    char* raw = g_api.status_json(id);
    std::string out = raw == nullptr ? "{\"state\":\"error\",\"code\":1099,\"message\":\"null status\"}" : raw;
    if (raw != nullptr) {
        g_api.free_str(raw);
    }
    return makeString(env, out);
}

napi_value setDnsServers(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string csv;
    if (argc < 1 || !getStringArg(env, argv[0], csv) || !ensureApi()) {
        return makeInt(env, -1);
    }
    if (g_api.set_dns_servers == nullptr) {
        return makeInt(env, -1);
    }
    return makeInt(env, g_api.set_dns_servers(csv.c_str()));
}

napi_value shrinkMemory(napi_env env, napi_callback_info info)
{
    (void)info;
    if (ensureApi() && g_api.optional_shrink != nullptr) {
        return makeInt(env, g_api.optional_shrink(1));
    }
#if defined(__GLIBC__)
    int trimmed = malloc_trim(0);
    return makeInt(env, trimmed > 0 ? 1 : 0);
#else
    return makeInt(env, 0);
#endif
}

napi_value Init(napi_env env, napi_value exports)
{
    napi_property_descriptor desc[] = {
        {"createSession", nullptr, createSession, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"start", nullptr, start, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"reload", nullptr, reload, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"stop", nullptr, stop, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"destroy", nullptr, destroy, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"attachTunFd", nullptr, attachTunFd, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"onNetworkChanged", nullptr, onNetworkChanged, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"statusJson", nullptr, statusJson, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setDnsServers", nullptr, setDnsServers, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"shrinkMemory", nullptr, shrinkMemory, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}

napi_module g_module = {
    1,
    0,
    nullptr,
    Init,
    "mutsumi_runtime",
    nullptr,
    {nullptr, nullptr, nullptr, nullptr},
};

} // namespace

extern "C" __attribute__((constructor)) void RegisterMutsumiRuntimeModule()
{
    napi_module_register(&g_module);
}
