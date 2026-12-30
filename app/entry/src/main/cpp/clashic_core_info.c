#include <napi/native_api.h>
#include <hilog/log.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "mutsumi_embed.h"

#define LOG_TAG_CORE "MutsumiCore"
#define LOG_TAG_BRIDGE "MutsumiBridge"
#define LOG_DOMAIN_CORE 0x0F0F

#define CLASHIC_HOME_MAX 512
#define CLASHIC_CONFIG_MAX (16u * 1024u * 1024u)
#define CLASHIC_TUN_MTU 1400

/* Function pointer table for the 10 standard mutsumi_embed.h C ABI symbols. */
typedef struct {
    mutsumi_handle_t* (*create)(const mutsumi_options_t* opts);
    int32_t (*start)(mutsumi_handle_t* h, const char* yaml, uint32_t len, int64_t epoch);
    int32_t (*reload)(mutsumi_handle_t* h, const char* yaml, uint32_t len, int64_t epoch);
    int32_t (*stop)(mutsumi_handle_t* h, int64_t epoch, int32_t timeout_ms);
    void    (*destroy)(mutsumi_handle_t* h);
    int32_t (*attach_tun_fd)(mutsumi_handle_t* h, int32_t fd, int32_t mtu, int64_t epoch);
    int32_t (*push_packet)(mutsumi_handle_t* h, const uint8_t* buf, uint32_t len);
    int32_t (*on_network_changed)(mutsumi_handle_t* h);
    char*   (*status_json)(mutsumi_handle_t* h);
    void    (*free_str)(char* ptr);
} mutsumi_api_t;

static pthread_mutex_t g_state_mu = PTHREAD_MUTEX_INITIALIZER;
static void* g_core_dl = NULL;
static int g_api_ready = 0;
static mutsumi_api_t g_api;
/* Optional 11th v2.0.0 symbol (mutsumi_cj_set_dns_servers); NULL on legacy cores. */
static int32_t (*g_set_dns_servers)(const char* csv) = NULL;
static mutsumi_handle_t* g_handle = NULL;
static int g_attached_tun_fd = -1;
static _Atomic uint64_t g_epoch = 1;
static _Atomic uint64_t g_protect_fd_calls = 0;
static _Atomic uint64_t g_log_lines = 0;

static void bridge_log_cb(int32_t level, const char* msg, void* user_ctx)
{
    (void)user_ctx;
    if (msg == NULL || msg[0] == '\0') return;
    atomic_fetch_add_explicit(&g_log_lines, 1, memory_order_relaxed);
    LogLevel prio = LOG_INFO;
    /* mutsumi log levels: 0=DEBUG, 1=INFO, 2=WARN, 3=ERROR, 4=SILENT */
    if (level <= 0) prio = LOG_DEBUG;
    else if (level == 1) prio = LOG_INFO;
    else if (level == 2) prio = LOG_WARN;
    else prio = LOG_ERROR;
    OH_LOG_Print(LOG_APP, prio, LOG_DOMAIN_CORE, LOG_TAG_CORE, "%{public}s", msg);
}

/* Process-level VPN protection is established via vpnConnection.protectProcessNet()
 * before the core starts. Recording per-fd invocations here is lock-free and safe
 * from any dial thread without risking deadlocks. */
static int32_t bridge_protect_fd_cb(int32_t fd, void* user_ctx)
{
    (void)fd;
    (void)user_ctx;
    uint64_t count = atomic_fetch_add_explicit(&g_protect_fd_calls, 1, memory_order_relaxed) + 1;
    if (count == 1 || (count % 50) == 0) {
        OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN_CORE, LOG_TAG_CORE,
            "protect_fd_cb invocations=%{public}llu", (unsigned long long)count);
    }
    return 1;
}

static int ensure_cangjie_and_api_locked(void)
{
    if (g_api_ready) return 1;

    if (getenv("CLASHIC_CJ_READY") == NULL) {
        void* rt = dlopen("libcangjie-runtime.so", RTLD_NOW | RTLD_GLOBAL);
        if (rt == NULL) {
            OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN_CORE, LOG_TAG_BRIDGE,
                "dlopen libcangjie-runtime.so failed: %{public}s", dlerror());
            return 0;
        }
        typedef int (*InitFn)(const void*);
        typedef int (*LoadInitFn)(const char*);
        if (getenv("cjHeapSize") == NULL) setenv("cjHeapSize", "1gb", 1);
        InitFn init = (InitFn)dlsym(rt, "InitCJRuntime");
        LoadInitFn loadInit = (LoadInitFn)dlsym(rt, "LoadCJLibraryWithInit");
        static unsigned char param[4096];
        int initRet = (init == NULL) ? -1 : init(param);
        if (initRet != 0 || loadInit == NULL || loadInit("libclashic_core.so") != 0) {
            OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN_CORE, LOG_TAG_BRIDGE,
                "InitCJRuntime/LoadCJLibraryWithInit failed ret=%{public}d", initRet);
            return 0;
        }
        setenv("CLASHIC_CJ_READY", "1", 1);
    }

    if (g_core_dl == NULL) {
        g_core_dl = dlopen("libclashic_core.so", RTLD_NOW | RTLD_GLOBAL);
        if (g_core_dl == NULL) {
            OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN_CORE, LOG_TAG_BRIDGE,
                "dlopen libclashic_core.so failed: %{public}s", dlerror());
            return 0;
        }
    }

    memset(&g_api, 0, sizeof(g_api));
    g_api.create             = dlsym(g_core_dl, "mutsumi_create");
    g_api.start              = dlsym(g_core_dl, "mutsumi_start");
    g_api.reload             = dlsym(g_core_dl, "mutsumi_reload");
    g_api.stop               = dlsym(g_core_dl, "mutsumi_stop");
    g_api.destroy            = dlsym(g_core_dl, "mutsumi_destroy");
    g_api.attach_tun_fd      = dlsym(g_core_dl, "mutsumi_attach_tun_fd");
    g_api.push_packet        = dlsym(g_core_dl, "mutsumi_push_packet");
    g_api.on_network_changed = dlsym(g_core_dl, "mutsumi_on_network_changed");
    g_api.status_json        = dlsym(g_core_dl, "mutsumi_status_json");
    g_api.free_str           = dlsym(g_core_dl, "mutsumi_free_str");

    if (!g_api.create || !g_api.start || !g_api.reload || !g_api.stop || !g_api.destroy ||
        !g_api.attach_tun_fd || !g_api.push_packet || !g_api.on_network_changed ||
        !g_api.status_json || !g_api.free_str) {
        OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN_CORE, LOG_TAG_BRIDGE,
            "missing one or more mutsumi_* symbols in libclashic_core.so");
        return 0;
    }

    g_api_ready = 1;
    /* Optional 11th symbol: resolved best-effort, absence must not block startup. */
    g_set_dns_servers = dlsym(g_core_dl, "mutsumi_cj_set_dns_servers");
    OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN_CORE, LOG_TAG_BRIDGE,
        "resolved 10/10 mutsumi_embed.h symbols (ABI v%{public}u), optional set_dns_servers %{public}s",
        (unsigned)MUTSUMI_EMBED_ABI_VERSION, g_set_dns_servers != NULL ? "present" : "absent (legacy core)");
    return 1;
}

static char* read_utf8_arg(napi_env env, napi_value input, size_t max_len, size_t* out_len)
{
    size_t len = 0, written = 0;
    if (napi_get_value_string_utf8(env, input, NULL, 0, &len) != napi_ok || len == 0 || len > max_len) {
        return NULL;
    }
    char* buf = (char*)calloc(len + 1, 1);
    if (buf == NULL) return NULL;
    if (napi_get_value_string_utf8(env, input, buf, len + 1, &written) != napi_ok || written != len ||
        memchr(buf, '\0', len) != NULL) {
        free(buf);
        return NULL;
    }
    if (out_len) *out_len = len;
    return buf;
}

static int parse_epoch_arg(napi_env env, napi_value input, int64_t* out_epoch)
{
    size_t len = 0;
    char* s = read_utf8_arg(env, input, 32, &len);
    if (s == NULL) return 0;
    char* end = NULL;
    unsigned long long v = strtoull(s, &end, 10);
    int ok = (end != NULL && *end == '\0');
    free(s);
    if (!ok) return 0;
    *out_epoch = (int64_t)(v & 0x7FFFFFFFFFFFFFFFULL);
    return 1;
}

static char* read_config_yaml(const char* home, uint32_t* out_len)
{
    char path[CLASHIC_HOME_MAX + 32];
    int n = snprintf(path, sizeof(path), "%s/config.yaml", home);
    if (n <= 0 || (size_t)n >= sizeof(path)) return NULL;
    FILE* fp = fopen(path, "rb");
    if (fp == NULL) {
        OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN_CORE, LOG_TAG_BRIDGE,
            "cannot open config.yaml");
        return NULL;
    }
    if (fseek(fp, 0, SEEK_END) != 0) { fclose(fp); return NULL; }
    long sz = ftell(fp);
    if (sz <= 0 || (uint64_t)sz > CLASHIC_CONFIG_MAX) { fclose(fp); return NULL; }
    if (fseek(fp, 0, SEEK_SET) != 0) { fclose(fp); return NULL; }
    char* buf = (char*)malloc((size_t)sz + 1);
    if (buf == NULL) { fclose(fp); return NULL; }
    size_t got = fread(buf, 1, (size_t)sz, fp);
    fclose(fp);
    if (got != (size_t)sz) { free(buf); return NULL; }
    buf[got] = '\0';
    *out_len = (uint32_t)got;
    return buf;
}

static void close_attached_tun_fd_locked(void)
{
    if (g_attached_tun_fd >= 0) {
        close(g_attached_tun_fd);
        g_attached_tun_fd = -1;
    }
}

typedef enum {
    JOB_LAUNCH = 1,
    JOB_RELOAD,
    JOB_ATTACH_TUN,
    JOB_STOP,
    JOB_NET_CHANGED,
    JOB_STATUS
} job_kind_t;

typedef struct {
    job_kind_t kind;
    napi_async_work work;
    napi_deferred deferred;
    char* home;
    int64_t epoch;
    int32_t fd;
    int32_t timeout_ms;
    int32_t result_i32;
    char* result_str;
} bridge_job_t;

static void free_job(bridge_job_t* j)
{
    if (!j) return;
    free(j->home);
    free(j->result_str);
    free(j);
}

static void execute_job(napi_env env, void* data)
{
    (void)env;
    bridge_job_t* j = (bridge_job_t*)data;

    if (j->kind == JOB_LAUNCH) {
        uint32_t yaml_len = 0;
        char* yaml = read_config_yaml(j->home, &yaml_len);
        if (yaml == NULL) {
            j->result_i32 = 0;
            return;
        }
        pthread_mutex_lock(&g_state_mu);
        if (!ensure_cangjie_and_api_locked()) {
            pthread_mutex_unlock(&g_state_mu);
            free(yaml);
            j->result_i32 = 0;
            return;
        }
        if (g_handle != NULL) {
            g_api.stop(g_handle, j->epoch, 3000);
            g_api.destroy(g_handle);
            g_handle = NULL;
            close_attached_tun_fd_locked();
        }
        mutsumi_options_t opts;
        memset(&opts, 0, sizeof(opts));
        opts.abi_version = MUTSUMI_EMBED_ABI_VERSION;
        opts.home_dir = j->home;
        opts.ca_pem = NULL;
        opts.low_memory = 0;
        opts.lenient_mode = 1;
        opts.protect_fd_cb = bridge_protect_fd_cb;
        opts.packet_write_cb = NULL;
        opts.log_cb = bridge_log_cb;
        opts.user_ctx = NULL;

        mutsumi_handle_t* h = g_api.create(&opts);
        if (h == NULL) {
            pthread_mutex_unlock(&g_state_mu);
            free(yaml);
            OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN_CORE, LOG_TAG_BRIDGE, "mutsumi_create failed");
            j->result_i32 = 0;
            return;
        }
        int32_t rc = g_api.start(h, yaml, yaml_len, j->epoch);
        free(yaml);
        if (rc != 0) {
            g_api.destroy(h);
            pthread_mutex_unlock(&g_state_mu);
            OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN_CORE, LOG_TAG_BRIDGE,
                "mutsumi_start failed rc=%{public}d", rc);
            j->result_i32 = 0;
            return;
        }
        g_handle = h;
        pthread_mutex_unlock(&g_state_mu);
        OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN_CORE, LOG_TAG_BRIDGE,
            "mutsumi_start ok epoch=%{public}lld yamlBytes=%{public}u", (long long)j->epoch, yaml_len);
        j->result_i32 = 1;
    } else if (j->kind == JOB_RELOAD) {
        uint32_t yaml_len = 0;
        char* yaml = read_config_yaml(j->home, &yaml_len);
        if (yaml == NULL) {
            j->result_i32 = 0;
            return;
        }
        pthread_mutex_lock(&g_state_mu);
        if (!g_api_ready || g_handle == NULL) {
            pthread_mutex_unlock(&g_state_mu);
            free(yaml);
            j->result_i32 = 0;
            return;
        }
        int32_t rc = g_api.reload(g_handle, yaml, yaml_len, j->epoch);
        pthread_mutex_unlock(&g_state_mu);
        free(yaml);
        OH_LOG_Print(LOG_APP, rc == 0 ? LOG_INFO : LOG_ERROR, LOG_DOMAIN_CORE, LOG_TAG_BRIDGE,
            "mutsumi_reload rc=%{public}d epoch=%{public}lld yamlBytes=%{public}u",
            rc, (long long)j->epoch, yaml_len);
        j->result_i32 = (rc == 0) ? 1 : 0;
    } else if (j->kind == JOB_ATTACH_TUN) {
        pthread_mutex_lock(&g_state_mu);
        if (!g_api_ready || g_handle == NULL || j->fd < 0) {
            if (j->fd >= 0) close(j->fd);
            pthread_mutex_unlock(&g_state_mu);
            j->result_i32 = 0;
            return;
        }
        int32_t rc = g_api.attach_tun_fd(g_handle, j->fd, CLASHIC_TUN_MTU, j->epoch);
        if (rc == 0) {
            close_attached_tun_fd_locked();
            g_attached_tun_fd = j->fd;
            j->result_i32 = 1;
        } else {
            close(j->fd);
            j->result_i32 = 0;
        }
        pthread_mutex_unlock(&g_state_mu);
        OH_LOG_Print(LOG_APP, rc == 0 ? LOG_INFO : LOG_ERROR, LOG_DOMAIN_CORE, LOG_TAG_BRIDGE,
            "mutsumi_attach_tun_fd rc=%{public}d fd=%{public}d epoch=%{public}lld",
            rc, j->fd, (long long)j->epoch);
    } else if (j->kind == JOB_STOP) {
        pthread_mutex_lock(&g_state_mu);
        if (g_api_ready && g_handle != NULL) {
            int32_t rc = g_api.stop(g_handle, j->epoch, j->timeout_ms);
            g_api.destroy(g_handle);
            g_handle = NULL;
            close_attached_tun_fd_locked();
            OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN_CORE, LOG_TAG_BRIDGE,
                "mutsumi_stop/destroy rc=%{public}d epoch=%{public}lld", rc, (long long)j->epoch);
            j->result_i32 = (rc == 0) ? 1 : 0;
        } else {
            close_attached_tun_fd_locked();
            j->result_i32 = 1;
        }
        pthread_mutex_unlock(&g_state_mu);
    } else if (j->kind == JOB_NET_CHANGED) {
        pthread_mutex_lock(&g_state_mu);
        if (g_api_ready && g_handle != NULL) {
            int32_t rc = g_api.on_network_changed(g_handle);
            OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN_CORE, LOG_TAG_BRIDGE,
                "mutsumi_on_network_changed rc=%{public}d", rc);
            j->result_i32 = (rc == 0) ? 1 : 0;
        } else {
            j->result_i32 = 0;
        }
        pthread_mutex_unlock(&g_state_mu);
    } else if (j->kind == JOB_STATUS) {
        pthread_mutex_lock(&g_state_mu);
        uint64_t prot = atomic_load_explicit(&g_protect_fd_calls, memory_order_relaxed);
        uint64_t logs = atomic_load_explicit(&g_log_lines, memory_order_relaxed);
        if (g_api_ready && g_handle != NULL) {
            char* raw = g_api.status_json(g_handle);
            size_t raw_len = raw ? strlen(raw) : 0;
            char* out = (char*)malloc(raw_len + 160);
            if (out != NULL) {
                if (raw && raw_len > 1 && raw[raw_len - 1] == '}') {
                    snprintf(out, raw_len + 160, "%.*s,\"protectFdCalls\":%llu,\"logLines\":%llu}",
                        (int)(raw_len - 1), raw, (unsigned long long)prot, (unsigned long long)logs);
                } else {
                    snprintf(out, raw_len + 160, "{\"state\":\"unknown\",\"protectFdCalls\":%llu,\"logLines\":%llu}",
                        (unsigned long long)prot, (unsigned long long)logs);
                }
                j->result_str = out;
            }
            if (raw) g_api.free_str(raw);
        } else {
            char* out = (char*)malloc(128);
            if (out != NULL) {
                snprintf(out, 128, "{\"state\":\"none\",\"protectFdCalls\":%llu,\"logLines\":%llu}",
                    (unsigned long long)prot, (unsigned long long)logs);
                j->result_str = out;
            }
        }
        pthread_mutex_unlock(&g_state_mu);
    }
}

static void complete_job(napi_env env, napi_status status, void* data)
{
    bridge_job_t* j = (bridge_job_t*)data;
    if (env != NULL) {
        napi_value val = NULL;
        if (status == napi_ok) {
            if (j->kind == JOB_STATUS) {
                const char* s = j->result_str ? j->result_str : "{\"state\":\"error\"}";
                if (napi_create_string_utf8(env, s, NAPI_AUTO_LENGTH, &val) == napi_ok) {
                    (void)napi_resolve_deferred(env, j->deferred, val);
                }
            } else {
                if (napi_create_int32(env, j->result_i32, &val) == napi_ok) {
                    (void)napi_resolve_deferred(env, j->deferred, val);
                }
            }
        } else {
            napi_value msg = NULL, err = NULL;
            if (napi_create_string_utf8(env, "mutsumi bridge job failed", NAPI_AUTO_LENGTH, &msg) == napi_ok &&
                napi_create_error(env, NULL, msg, &err) == napi_ok) {
                (void)napi_reject_deferred(env, j->deferred, err);
            }
        }
        (void)napi_delete_async_work(env, j->work);
    }
    free_job(j);
}

static napi_value queue_job(napi_env env, bridge_job_t* j, const char* name_str)
{
    napi_value promise = NULL, name = NULL;
    if (napi_create_promise(env, &j->deferred, &promise) != napi_ok ||
        napi_create_string_utf8(env, name_str, NAPI_AUTO_LENGTH, &name) != napi_ok ||
        napi_create_async_work(env, NULL, name, execute_job, complete_job, j, &j->work) != napi_ok ||
        napi_queue_async_work(env, j->work) != napi_ok) {
        if (j->work != NULL) (void)napi_delete_async_work(env, j->work);
        free_job(j);
        napi_throw_error(env, NULL, "cannot queue mutsumi bridge job");
        return NULL;
    }
    return promise;
}

static napi_value CoreRuntimeVersion(napi_env env, napi_callback_info info)
{
    (void)info;
    napi_value out = NULL;
    napi_create_string_utf8(env, "mutsumi-embed-abi-1", NAPI_AUTO_LENGTH, &out);
    return out;
}

static napi_value resolve_epoch_string(napi_env env, uint64_t ep)
{
    char buf[32];
    snprintf(buf, sizeof(buf), "%llu", (unsigned long long)ep);
    napi_deferred d = NULL;
    napi_value promise = NULL, str = NULL;
    if (napi_create_promise(env, &d, &promise) != napi_ok ||
        napi_create_string_utf8(env, buf, NAPI_AUTO_LENGTH, &str) != napi_ok) {
        return NULL;
    }
    (void)napi_resolve_deferred(env, d, str);
    return promise;
}

static napi_value LifecycleEpochAsync(napi_env env, napi_callback_info info)
{
    (void)info;
    return resolve_epoch_string(env, atomic_load_explicit(&g_epoch, memory_order_relaxed));
}

static napi_value CancelLifecycleAsync(napi_env env, napi_callback_info info)
{
    (void)info;
    uint64_t next = atomic_fetch_add_explicit(&g_epoch, 1, memory_order_relaxed) + 1;
    return resolve_epoch_string(env, next);
}

static napi_value LaunchAtEpochAsync(napi_env env, napi_callback_info info)
{
    size_t argc = 3;
    napi_value args[3] = { NULL, NULL, NULL };
    int64_t epoch = 0;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc != 3 ||
        !parse_epoch_arg(env, args[2], &epoch)) {
        napi_throw_type_error(env, NULL, "invalid launchAtEpochAsync arguments");
        return NULL;
    }
    char* home = read_utf8_arg(env, args[0], CLASHIC_HOME_MAX, NULL);
    if (home == NULL) {
        napi_throw_type_error(env, NULL, "invalid home path");
        return NULL;
    }
    bridge_job_t* j = (bridge_job_t*)calloc(1, sizeof(*j));
    if (!j) { free(home); return NULL; }
    j->kind = JOB_LAUNCH;
    j->home = home;
    j->epoch = epoch;
    return queue_job(env, j, "mutsumi_start");
}

static napi_value ReloadAtEpochAsync(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value args[2] = { NULL, NULL };
    int64_t epoch = 0;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc != 2 ||
        !parse_epoch_arg(env, args[1], &epoch)) {
        napi_throw_type_error(env, NULL, "invalid reloadAtEpochAsync arguments");
        return NULL;
    }
    char* home = read_utf8_arg(env, args[0], CLASHIC_HOME_MAX, NULL);
    if (home == NULL) {
        napi_throw_type_error(env, NULL, "invalid home path");
        return NULL;
    }
    bridge_job_t* j = (bridge_job_t*)calloc(1, sizeof(*j));
    if (!j) { free(home); return NULL; }
    j->kind = JOB_RELOAD;
    j->home = home;
    j->epoch = epoch;
    return queue_job(env, j, "mutsumi_reload");
}

static napi_value StartTunAtEpochAsync(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value args[2] = { NULL, NULL };
    double raw_fd = -1;
    int64_t epoch = 0;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc != 2 ||
        napi_get_value_double(env, args[0], &raw_fd) != napi_ok ||
        raw_fd < 0 || raw_fd > (double)INT32_MAX ||
        !parse_epoch_arg(env, args[1], &epoch)) {
        napi_throw_type_error(env, NULL, "invalid startTunAtEpochAsync arguments");
        return NULL;
    }
    int dup_fd = fcntl((int)raw_fd, F_DUPFD_CLOEXEC, 0);
    if (dup_fd < 0) {
        napi_throw_error(env, NULL, "cannot duplicate TUN fd");
        return NULL;
    }
    bridge_job_t* j = (bridge_job_t*)calloc(1, sizeof(*j));
    if (!j) { close(dup_fd); return NULL; }
    j->kind = JOB_ATTACH_TUN;
    j->fd = dup_fd;
    j->epoch = epoch;
    return queue_job(env, j, "mutsumi_attach_tun_fd");
}

static napi_value StopCheckedAsync(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value args[2] = { NULL, NULL };
    int64_t epoch = 0;
    int32_t timeout_ms = 5000;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc != 2 ||
        !parse_epoch_arg(env, args[0], &epoch)) {
        napi_throw_type_error(env, NULL, "invalid stopCheckedAsync arguments");
        return NULL;
    }
    (void)napi_get_value_int32(env, args[1], &timeout_ms);
    bridge_job_t* j = (bridge_job_t*)calloc(1, sizeof(*j));
    if (!j) return NULL;
    j->kind = JOB_STOP;
    j->epoch = epoch;
    j->timeout_ms = timeout_ms > 0 ? timeout_ms : 5000;
    return queue_job(env, j, "mutsumi_stop");
}

static napi_value OnNetworkChangedAsync(napi_env env, napi_callback_info info)
{
    (void)info;
    bridge_job_t* j = (bridge_job_t*)calloc(1, sizeof(*j));
    if (!j) return NULL;
    j->kind = JOB_NET_CHANGED;
    return queue_job(env, j, "mutsumi_on_network_changed");
}

static napi_value StatusJsonAsync(napi_env env, napi_callback_info info)
{
    (void)info;
    bridge_job_t* j = (bridge_job_t*)calloc(1, sizeof(*j));
    if (!j) return NULL;
    j->kind = JOB_STATUS;
    return queue_job(env, j, "mutsumi_status_json");
}

/* Sync bridge for the optional 11th symbol mutsumi_cj_set_dns_servers.
 * Empty csv clears the system DNS servers (cabi contract: NULL/blank => clear).
 * Returns the kernel rc; -1 means the symbol is unavailable (legacy core) or the
 * runtime failed to initialize. */
#define CLASHIC_DNS_CSV_MAX 4096

static napi_value SetDnsServers(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value args[1] = { NULL };
    size_t len = 0;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc < 1 ||
        napi_get_value_string_utf8(env, args[0], NULL, 0, &len) != napi_ok || len > CLASHIC_DNS_CSV_MAX) {
        napi_throw_type_error(env, NULL, "invalid setDnsServers arguments");
        return NULL;
    }
    char* csv = NULL;
    if (len > 0) {
        csv = read_utf8_arg(env, args[0], CLASHIC_DNS_CSV_MAX, NULL);
        if (csv == NULL) {
            napi_throw_type_error(env, NULL, "invalid setDnsServers arguments");
            return NULL;
        }
    }
    int32_t rc = -1;
    pthread_mutex_lock(&g_state_mu);
    if (ensure_cangjie_and_api_locked() && g_set_dns_servers != NULL) {
        rc = g_set_dns_servers(csv);
    }
    pthread_mutex_unlock(&g_state_mu);
    free(csv);
    OH_LOG_Print(LOG_APP, rc == -1 ? LOG_WARN : LOG_INFO, LOG_DOMAIN_CORE, LOG_TAG_BRIDGE,
        "setDnsServers rc=%{public}d csvBytes=%{public}u", rc, (unsigned)len);
    napi_value out = NULL;
    if (napi_create_int32(env, rc, &out) != napi_ok) return NULL;
    return out;
}

static napi_value UnsupportedAsync(napi_env env, napi_callback_info info)
{
    (void)info;
    napi_deferred d = NULL;
    napi_value promise = NULL, val = NULL;
    if (napi_create_promise(env, &d, &promise) != napi_ok ||
        napi_create_int32(env, 0, &val) != napi_ok) {
        return NULL;
    }
    (void)napi_resolve_deferred(env, d, val);
    return promise;
}

static napi_value UnsupportedBufferAsync(napi_env env, napi_callback_info info)
{
    (void)info;
    napi_deferred d = NULL;
    napi_value promise = NULL, buf = NULL;
    void* data = NULL;
    if (napi_create_promise(env, &d, &promise) != napi_ok ||
        napi_create_arraybuffer(env, 0, &data, &buf) != napi_ok) {
        return NULL;
    }
    (void)napi_resolve_deferred(env, d, buf);
    return promise;
}

static napi_value Init(napi_env env, napi_value exports)
{
    napi_property_descriptor methods[] = {
        {"goRuntimeVersion", NULL, CoreRuntimeVersion, NULL, NULL, NULL, napi_default, NULL},
        {"lifecycleEpochAsync", NULL, LifecycleEpochAsync, NULL, NULL, NULL, napi_default, NULL},
        {"cancelLifecycleAsync", NULL, CancelLifecycleAsync, NULL, NULL, NULL, napi_default, NULL},
        {"launchAtEpochAsync", NULL, LaunchAtEpochAsync, NULL, NULL, NULL, napi_default, NULL},
        {"reloadAtEpochAsync", NULL, ReloadAtEpochAsync, NULL, NULL, NULL, napi_default, NULL},
        {"startTunAtEpochAsync", NULL, StartTunAtEpochAsync, NULL, NULL, NULL, napi_default, NULL},
        {"stopCheckedAsync", NULL, StopCheckedAsync, NULL, NULL, NULL, napi_default, NULL},
        {"onNetworkChangedAsync", NULL, OnNetworkChangedAsync, NULL, NULL, NULL, napi_default, NULL},
        {"statusJsonAsync", NULL, StatusJsonAsync, NULL, NULL, NULL, napi_default, NULL},
        {"setDnsServers", NULL, SetDnsServers, NULL, NULL, NULL, napi_default, NULL},
        /* Safe no-op compat for unused legacy ArkTS helper modules (zero old symbols). */
        {"checkHealthAtEpochAsync", NULL, UnsupportedAsync, NULL, NULL, NULL, napi_default, NULL},
        {"cancelHealthAtEpochAsync", NULL, UnsupportedAsync, NULL, NULL, NULL, napi_default, NULL},
        {"setDisabledNodesAtEpochAsync", NULL, UnsupportedAsync, NULL, NULL, NULL, napi_default, NULL},
        {"nodeRuntimeAtEpochAsync", NULL, UnsupportedBufferAsync, NULL, NULL, NULL, napi_default, NULL},
    };
    if (napi_define_properties(env, exports, sizeof(methods) / sizeof(methods[0]), methods) != napi_ok) {
        return NULL;
    }
    return exports;
}

static napi_module module = {
    .nm_version = 1,
    .nm_register_func = Init,
    .nm_modname = "clashic_core_info",
};

__attribute__((constructor)) void RegisterClashicCoreInfo(void)
{
    napi_module_register(&module);
}
