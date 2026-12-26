#include "napi/native_api.h"
#include "hilog/log.h"
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x0000
#define LOG_TAG "ClashicControlNapi"

typedef char* (*cj_invoke_fn)(const char*, const char*, const char*, const char*, const char*);
typedef char* (*cj_invoke_bytes_fn)(const uint8_t*, int64_t, const char*);
typedef void (*cj_free_fn)(char*);

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static void* g_cj_handle = NULL;
static cj_invoke_fn g_invoke = NULL;
static cj_invoke_bytes_fn g_invoke_bytes = NULL;
static cj_free_fn g_free = NULL;
static char g_load_err[512] = {0};

static void preload_runtime_deps(const char* origin_dir) {
  static const char* const kOriginLibs[] = {
    "libc++.so",
    "libboundscheck.so",
    "libcangjie-runtime.so"
  };
  static const char* const kRuntimeLibs[] = {
    "libcangjie-std-io.so",
    "libcangjie-std-binary.so",
    "libcangjie-std-math.numeric.so"
  };
  char path[512];
  for (size_t i = 0; i < sizeof(kOriginLibs) / sizeof(kOriginLibs[0]); i++) {
    snprintf(path, sizeof(path), "%s/%s", origin_dir, kOriginLibs[i]);
    void* h = dlopen(path, RTLD_LAZY | RTLD_GLOBAL);
    if (!h) {
      const char* err = dlerror();
      OH_LOG_WARN(LOG_APP, "preload %s skipped: %{public}s", path, err ? err : "unknown");
    }
  }
  for (size_t i = 0; i < sizeof(kRuntimeLibs) / sizeof(kRuntimeLibs[0]); i++) {
    snprintf(path, sizeof(path), "%s/runtime/%s", origin_dir, kRuntimeLibs[i]);
    void* h = dlopen(path, RTLD_LAZY | RTLD_GLOBAL);
    if (!h) {
      const char* err = dlerror();
      OH_LOG_WARN(LOG_APP, "preload %s skipped: %{public}s", path, err ? err : "unknown");
    }
  }
}

static int ensure_loaded(void) {
  pthread_mutex_lock(&g_lock);
  if (g_invoke != NULL && g_invoke_bytes != NULL && g_free != NULL) {
    pthread_mutex_unlock(&g_lock);
    return 1;
  }

  // Derive $ORIGIN from this .so's own path and preload runtime/*.so deps first
  // because HarmonyOS musl does not inherit RUNPATH into transitive dlopen calls.
  char origin_dir[256] = {0};
  Dl_info info;
  if (dladdr((void*)&ensure_loaded, &info) != 0 && info.dli_fname != NULL) {
    strncpy(origin_dir, info.dli_fname, sizeof(origin_dir) - 1);
    char* slash = strrchr(origin_dir, '/');
    if (slash != NULL) {
      *slash = '\0';
      preload_runtime_deps(origin_dir);
    }
  }

  dlerror();
  if (origin_dir[0] != '\0') {
    char entry_path[512];
    snprintf(entry_path, sizeof(entry_path), "%s/libohos_app_cangjie_entry.so", origin_dir);
    g_cj_handle = dlopen(entry_path, RTLD_LAZY | RTLD_GLOBAL);
  }
  if (!g_cj_handle) {
    g_cj_handle = dlopen("libohos_app_cangjie_entry.so", RTLD_LAZY | RTLD_GLOBAL);
  }
  if (!g_cj_handle) {
    const char* err = dlerror();
    snprintf(g_load_err, sizeof(g_load_err), "dlopen libohos_app_cangjie_entry.so failed: %s", err ? err : "unknown");
    OH_LOG_ERROR(LOG_APP, "%{public}s", g_load_err);
    pthread_mutex_unlock(&g_lock);
    return 0;
  }
  g_invoke = (cj_invoke_fn)dlsym(g_cj_handle, "cj_clashic_control_invoke");
  g_invoke_bytes = (cj_invoke_bytes_fn)dlsym(g_cj_handle, "cj_clashic_control_invoke_bytes");
  g_free = (cj_free_fn)dlsym(g_cj_handle, "cj_clashic_control_free");
  if (!g_invoke || !g_invoke_bytes || !g_free) {
    const char* err = dlerror();
    snprintf(g_load_err, sizeof(g_load_err), "dlsym cj_clashic_control_* failed: %s", err ? err : "missing symbol");
    OH_LOG_ERROR(LOG_APP, "%{public}s", g_load_err);
    pthread_mutex_unlock(&g_lock);
    return 0;
  }
  OH_LOG_INFO(LOG_APP, "Loaded libohos_app_cangjie_entry.so @C facade successfully");
  pthread_mutex_unlock(&g_lock);
  return 1;
}

static napi_value make_error_json(napi_env env, const char* code, const char* msg) {
  char buf[768];
  snprintf(buf, sizeof(buf), "{\"ok\":false,\"error\":{\"code\":\"%s\",\"message\":\"%s\",\"detail\":\"\"}}", code, msg ? msg : "");
  napi_value out = NULL;
  napi_create_string_utf8(env, buf, NAPI_AUTO_LENGTH, &out);
  return out;
}

static char* arg_to_utf8(napi_env env, napi_value val) {
  napi_valuetype t = napi_undefined;
  if (napi_typeof(env, val, &t) != napi_ok || t == napi_undefined || t == napi_null) {
    return strdup("");
  }
  if (t == napi_boolean) {
    bool b = false;
    napi_get_value_bool(env, val, &b);
    return strdup(b ? "true" : "false");
  }
  if (t == napi_number) {
    double d = 0;
    napi_get_value_double(env, val, &d);
    char num[64];
    snprintf(num, sizeof(num), "%lld", (long long)d);
    return strdup(num);
  }
  size_t len = 0;
  if (napi_get_value_string_utf8(env, val, NULL, 0, &len) != napi_ok) {
    return strdup("");
  }
  char* buf = (char*)malloc(len + 1);
  if (!buf) {
    return strdup("");
  }
  napi_get_value_string_utf8(env, val, buf, len + 1, &len);
  buf[len] = '\0';
  return buf;
}

static napi_value invoke_named(napi_env env, napi_callback_info info, const char* method) {
  if (!ensure_loaded()) {
    return make_error_json(env, "CONTROL_MODULE_LOAD_FAILED", g_load_err);
  }
  size_t argc = 4;
  napi_value argv[4];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);

  char* a[4];
  for (int i = 0; i < 4; i++) {
    a[i] = (i < (int)argc) ? arg_to_utf8(env, argv[i]) : strdup("");
  }
  char* res = g_invoke(method, a[0], a[1], a[2], a[3]);
  for (int i = 0; i < 4; i++) {
    free(a[i]);
  }
  napi_value out = NULL;
  if (res) {
    napi_create_string_utf8(env, res, NAPI_AUTO_LENGTH, &out);
    g_free(res);
  } else {
    napi_create_string_utf8(env, "{\"ok\":false,\"error\":{\"code\":\"CJ_NULL\",\"message\":\"Cangjie returned null\",\"detail\":\"\"}}", NAPI_AUTO_LENGTH, &out);
  }
  return out;
}

#define DEFINE_WRAPPER(fn_name, method_str) \
  static napi_value fn_name(napi_env env, napi_callback_info info) { \
    return invoke_named(env, info, method_str); \
  }

DEFINE_WRAPPER(fn_init, "init")
DEFINE_WRAPPER(fn_getSnapshot, "getSnapshot")
DEFINE_WRAPPER(fn_clearError, "clearError")
DEFINE_WRAPPER(fn_beginStart, "beginStart")
DEFINE_WRAPPER(fn_markTunReady, "markTunReady")
DEFINE_WRAPPER(fn_markCoreStarting, "markCoreStarting")
DEFINE_WRAPPER(fn_completeCoreStart, "completeCoreStart")
DEFINE_WRAPPER(fn_failTransition, "failTransition")
DEFINE_WRAPPER(fn_stopVpn, "stopVpn")
DEFINE_WRAPPER(fn_handleWatchdogTimeout, "handleWatchdogTimeout")
DEFINE_WRAPPER(fn_reconcileVpnState, "reconcileVpnState")
DEFINE_WRAPPER(fn_switchProfile, "switchProfile")
DEFINE_WRAPPER(fn_listProfiles, "listProfiles")
DEFINE_WRAPPER(fn_deleteProfile, "deleteProfile")
DEFINE_WRAPPER(fn_startHttpFlow, "startHttpFlow")
DEFINE_WRAPPER(fn_submitHttpResponse, "submitHttpResponse")
DEFINE_WRAPPER(fn_parseAndImportPayload, "parseAndImportPayload")
DEFINE_WRAPPER(fn_readmeLoginAndImport, "readmeLoginAndImport")
DEFINE_WRAPPER(fn_refreshProfile, "refreshProfile")
DEFINE_WRAPPER(fn_optimisticSelectProxy, "optimisticSelectProxy")
DEFINE_WRAPPER(fn_confirmSelectProxy, "confirmSelectProxy")
DEFINE_WRAPPER(fn_rollbackSelectProxy, "rollbackSelectProxy")
DEFINE_WRAPPER(fn_nextDelayGeneration, "nextDelayGeneration")
DEFINE_WRAPPER(fn_cancelDelayTests, "cancelDelayTests")
DEFINE_WRAPPER(fn_getProfileContent, "getProfileContent")
DEFINE_WRAPPER(fn_getActiveProfilePath, "getActiveProfilePath")

static napi_value fn_importRawFileBytes(napi_env env, napi_callback_info info) {
  if (!ensure_loaded()) {
    return make_error_json(env, "CONTROL_MODULE_LOAD_FAILED", g_load_err);
  }
  size_t argc = 2;
  napi_value argv[2];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 1) {
    return make_error_json(env, "INVALID_BYTES", "Missing ArrayBuffer argument");
  }
  bool is_ab = false;
  napi_is_arraybuffer(env, argv[0], &is_ab);
  if (!is_ab) {
    return make_error_json(env, "INVALID_BYTES", "First argument must be an ArrayBuffer");
  }
  void* data = NULL;
  size_t len = 0;
  napi_get_arraybuffer_info(env, argv[0], &data, &len);
  char* name = (argc >= 2) ? arg_to_utf8(env, argv[1]) : strdup("Imported File");
  char* res = g_invoke_bytes((const uint8_t*)data, (int64_t)len, name);
  free(name);
  napi_value out = NULL;
  if (res) {
    napi_create_string_utf8(env, res, NAPI_AUTO_LENGTH, &out);
    g_free(res);
  } else {
    napi_create_string_utf8(env, "{\"ok\":false,\"error\":{\"code\":\"CJ_NULL\",\"message\":\"Cangjie returned null\",\"detail\":\"\"}}", NAPI_AUTO_LENGTH, &out);
  }
  return out;
}

static napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor desc[] = {
    {"init", NULL, fn_init, NULL, NULL, NULL, napi_default, NULL},
    {"getSnapshot", NULL, fn_getSnapshot, NULL, NULL, NULL, napi_default, NULL},
    {"clearError", NULL, fn_clearError, NULL, NULL, NULL, napi_default, NULL},
    {"beginStart", NULL, fn_beginStart, NULL, NULL, NULL, napi_default, NULL},
    {"markTunReady", NULL, fn_markTunReady, NULL, NULL, NULL, napi_default, NULL},
    {"markCoreStarting", NULL, fn_markCoreStarting, NULL, NULL, NULL, napi_default, NULL},
    {"completeCoreStart", NULL, fn_completeCoreStart, NULL, NULL, NULL, napi_default, NULL},
    {"failTransition", NULL, fn_failTransition, NULL, NULL, NULL, napi_default, NULL},
    {"stopVpn", NULL, fn_stopVpn, NULL, NULL, NULL, napi_default, NULL},
    {"handleWatchdogTimeout", NULL, fn_handleWatchdogTimeout, NULL, NULL, NULL, napi_default, NULL},
    {"reconcileVpnState", NULL, fn_reconcileVpnState, NULL, NULL, NULL, napi_default, NULL},
    {"switchProfile", NULL, fn_switchProfile, NULL, NULL, NULL, napi_default, NULL},
    {"listProfiles", NULL, fn_listProfiles, NULL, NULL, NULL, napi_default, NULL},
    {"deleteProfile", NULL, fn_deleteProfile, NULL, NULL, NULL, napi_default, NULL},
    {"startHttpFlow", NULL, fn_startHttpFlow, NULL, NULL, NULL, napi_default, NULL},
    {"submitHttpResponse", NULL, fn_submitHttpResponse, NULL, NULL, NULL, napi_default, NULL},
    {"parseAndImportPayload", NULL, fn_parseAndImportPayload, NULL, NULL, NULL, napi_default, NULL},
    {"importRawFileBytes", NULL, fn_importRawFileBytes, NULL, NULL, NULL, napi_default, NULL},
    {"readmeLoginAndImport", NULL, fn_readmeLoginAndImport, NULL, NULL, NULL, napi_default, NULL},
    {"refreshProfile", NULL, fn_refreshProfile, NULL, NULL, NULL, napi_default, NULL},
    {"optimisticSelectProxy", NULL, fn_optimisticSelectProxy, NULL, NULL, NULL, napi_default, NULL},
    {"confirmSelectProxy", NULL, fn_confirmSelectProxy, NULL, NULL, NULL, napi_default, NULL},
    {"rollbackSelectProxy", NULL, fn_rollbackSelectProxy, NULL, NULL, NULL, napi_default, NULL},
    {"nextDelayGeneration", NULL, fn_nextDelayGeneration, NULL, NULL, NULL, napi_default, NULL},
    {"cancelDelayTests", NULL, fn_cancelDelayTests, NULL, NULL, NULL, napi_default, NULL},
    {"getProfileContent", NULL, fn_getProfileContent, NULL, NULL, NULL, napi_default, NULL},
    {"getActiveProfilePath", NULL, fn_getActiveProfilePath, NULL, NULL, NULL, napi_default, NULL},
  };
  napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
  return exports;
}

static napi_module clashicControlModule = {
  .nm_version = 1,
  .nm_flags = 0,
  .nm_filename = NULL,
  .nm_register_func = Init,
  .nm_modname = "clashic_control",
  .nm_priv = ((void*)0),
  .reserved = {0},
};

__attribute__((constructor)) void RegisterClashicControlModule(void) {
  napi_module_register(&clashicControlModule);
}
