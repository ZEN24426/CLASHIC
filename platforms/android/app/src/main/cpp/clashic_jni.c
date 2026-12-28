#define _GNU_SOURCE
#include <android/log.h>
#include <dlfcn.h>
#include <jni.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define LOG_TAG "CLASHIC_JNI"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

/* Exact 64-bit C ABI layout matching mutsumi/modules/mortis_ctl/src/embed/cabi.cj */
typedef int32_t (*mutsumi_protect_fd_cb)(int32_t fd, void *user_ctx);
typedef int32_t (*mutsumi_packet_write_cb)(const uint8_t *buf, uint32_t len, void *user_ctx);
typedef void (*mutsumi_log_cb)(int32_t level, const char *msg, void *user_ctx);

typedef struct MutsumiOptions {
    uint32_t abi_version;
    uint32_t _pad;
    const char *home_dir;
    const char *ca_pem;
    int32_t low_memory;
    int32_t lenient_mode;
    mutsumi_protect_fd_cb protect_fd_cb;
    mutsumi_packet_write_cb packet_write_cb;
    mutsumi_log_cb log_cb;
    void *user_ctx;
} MutsumiOptions;

typedef struct MutsumiApi {
    int64_t (*create)(const MutsumiOptions *opts);
    int32_t (*start)(int64_t id, const uint8_t *yaml, uint32_t len, int64_t epoch);
    int32_t (*reload)(int64_t id, const uint8_t *yaml, uint32_t len, int64_t epoch);
    int32_t (*stop)(int64_t id, int64_t epoch, int32_t timeout_ms);
    void (*destroy)(int64_t id);
    int32_t (*attach_tun_fd)(int64_t id, int32_t fd, int32_t mtu, int64_t epoch);
    int32_t (*push_packet)(int64_t id, const uint8_t *buf, uint32_t len);
    int32_t (*on_network_changed)(int64_t id);
    char *(*status_json)(int64_t id);
    void (*free_str)(char *ptr);
    int32_t (*set_dns_servers)(const char *csv);
} MutsumiApi;

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static JavaVM *g_jvm = NULL;
static jclass g_bridge_cls = NULL;
static jmethodID g_protect_mid = NULL;
static jmethodID g_log_mid = NULL;
static void *g_core_dl = NULL;
static int g_rt_ready = 0;
static MutsumiApi g_api;
static char g_last_init_error[512] = "";
static char g_native_lib_dir[512] = "";

static void set_last_init_error(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(g_last_init_error, sizeof(g_last_init_error), fmt, ap);
    va_end(ap);
    LOGE("%s", g_last_init_error);
}

static void *dlopen_with_fallback(const char *so_name, char *err_buf, size_t err_cap) {
    dlerror();
    void *h = dlopen(so_name, RTLD_NOW | RTLD_GLOBAL);
    if (h != NULL) return h;
    const char *e1 = dlerror();
    if (g_native_lib_dir[0] != '\0') {
        char full[768];
        snprintf(full, sizeof(full), "%s/%s", g_native_lib_dir, so_name);
        dlerror();
        h = dlopen(full, RTLD_NOW | RTLD_GLOBAL);
        if (h != NULL) return h;
        const char *e2 = dlerror();
        snprintf(err_buf, err_cap, "dlopen(%s)=%s | dlopen(%s)=%s",
                 so_name, e1 ? e1 : "null", full, e2 ? e2 : "null");
        return NULL;
    }
    snprintf(err_buf, err_cap, "dlopen(%s)=%s", so_name, e1 ? e1 : "null");
    return NULL;
}

/* Thread-local detach helper so native Cangjie dialer threads never leak JNI attachment */
static pthread_key_t g_detach_key;
static pthread_once_t g_key_once = PTHREAD_ONCE_INIT;

static void detach_thread_dtor(void *ptr) {
    (void)ptr;
    if (g_jvm != NULL) {
        (*g_jvm)->DetachCurrentThread(g_jvm);
    }
}

static void make_detach_key(void) {
    pthread_key_create(&g_detach_key, detach_thread_dtor);
}

static int is_on_pthread_stack(void) {
#if defined(__ANDROID__) || defined(__linux__)
    pthread_attr_t attr;
    if (pthread_getattr_np(pthread_self(), &attr) != 0) {
        return 0;
    }
    void *stack_addr = NULL;
    size_t stack_size = 0;
    int ok = (pthread_attr_getstack(&attr, &stack_addr, &stack_size) == 0);
    pthread_attr_destroy(&attr);
    if (!ok || stack_addr == NULL || stack_size == 0) {
        return 0;
    }
    uintptr_t sp = (uintptr_t)__builtin_frame_address(0);
    uintptr_t lo = (uintptr_t)stack_addr;
    uintptr_t hi = lo + stack_size;
    return (sp >= lo && sp < hi) ? 1 : 0;
#else
    return 1;
#endif
}

static JNIEnv *get_jni_env(void) {
    if (g_jvm == NULL) return NULL;
    JNIEnv *env = NULL;
    jint st = (*g_jvm)->GetEnv(g_jvm, (void **)&env, JNI_VERSION_1_6);
    if (st == JNI_OK) return env;
    if (st == JNI_EDETACHED) {
        if (!is_on_pthread_stack()) {
            /* Do NOT call ART AttachCurrentThread from a Cangjie coroutine stack */
            return NULL;
        }
        pthread_once(&g_key_once, make_detach_key);
        if ((*g_jvm)->AttachCurrentThread(g_jvm, &env, NULL) == JNI_OK) {
            pthread_setspecific(g_detach_key, (void *)1);
            return env;
        }
    }
    return NULL;
}

static int32_t bridge_protect_fd_cb(int32_t fd, void *user_ctx) {
    (void)user_ctx;
    JNIEnv *env = get_jni_env();
    if (env == NULL || g_bridge_cls == NULL || g_protect_mid == NULL) return 1;
    jboolean ok = (*env)->CallStaticBooleanMethod(env, g_bridge_cls, g_protect_mid, (jint)fd);
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        return 0;
    }
    return ok ? 1 : 0;
}

static void bridge_log_cb(int32_t level, const char *msg, void *user_ctx) {
    (void)user_ctx;
    if (msg == NULL) return;
    int prio = (level >= 3) ? ANDROID_LOG_ERROR : (level == 2 ? ANDROID_LOG_WARN : ANDROID_LOG_INFO);
    __android_log_print(prio, "MUTSUMI", "%s", msg);

    JNIEnv *env = get_jni_env();
    if (env == NULL || g_bridge_cls == NULL || g_log_mid == NULL) return;
    jstring jmsg = (*env)->NewStringUTF(env, msg);
    if (jmsg != NULL) {
        (*env)->CallStaticVoidMethod(env, g_bridge_cls, g_log_mid, (jint)level, jmsg);
        if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
        (*env)->DeleteLocalRef(env, jmsg);
    }
}

static int ensure_mutsumi_loaded_locked(void) {
    if (g_core_dl != NULL) return 1;
    g_last_init_error[0] = '\0';
    char err_buf[448];
    err_buf[0] = '\0';

    if (!g_rt_ready) {
        void *rt = dlopen_with_fallback("libcangjie-runtime.so", err_buf, sizeof(err_buf));
        if (rt == NULL) {
            set_last_init_error("load libcangjie-runtime.so failed: %s", err_buf);
            return 0;
        }
        typedef int (*InitFn)(const void *);
        typedef int (*LoadInitFn)(const char *);
        if (getenv("cjHeapSize") == NULL) setenv("cjHeapSize", "512mb", 1);
        if (getenv("cjStackSize") == NULL) setenv("cjStackSize", "512kb", 1);
        InitFn init = (InitFn)dlsym(rt, "InitCJRuntime");
        LoadInitFn loadInit = (LoadInitFn)dlsym(rt, "LoadCJLibraryWithInit");
        if (init == NULL || loadInit == NULL) {
            set_last_init_error("dlsym runtime entry failed: InitCJRuntime=%p LoadCJLibraryWithInit=%p",
                                (void *)init, (void *)loadInit);
            return 0;
        }
        static unsigned char param[4096];
        memset(param, 0, sizeof(param));
        int ret = init(param);
        if (ret != 0) {
            set_last_init_error("InitCJRuntime failed: ret=%d", ret);
            return 0;
        }
        int loadRet = loadInit("libmutsumi.so");
        if (loadRet != 0) {
            const char *err1 = dlerror();
            char err1_copy[192];
            snprintf(err1_copy, sizeof(err1_copy), "%s", err1 ? err1 : "none");
            int loadRet2 = -9999;
            if (g_native_lib_dir[0] != '\0') {
                char full[768];
                snprintf(full, sizeof(full), "%s/libmutsumi.so", g_native_lib_dir);
                dlerror();
                loadRet2 = loadInit(full);
            }
            if (loadRet2 != 0) {
                char probe_err[320];
                probe_err[0] = '\0';
                void *probe = dlopen_with_fallback("libmutsumi.so", probe_err, sizeof(probe_err));
                if (probe != NULL) {
                    dlclose(probe);
                    snprintf(probe_err, sizeof(probe_err), "dlopen succeeded (unexpected LoadCJLibraryWithInit failure)");
                }
                set_last_init_error("LoadCJLibraryWithInit(libmutsumi.so) failed: ret1=%d dlerr1=%s | ret2(full)=%d | probe=%s",
                                    loadRet, err1_copy, loadRet2, probe_err);
                return 0;
            }
        }
        g_rt_ready = 1;
    }

    g_core_dl = dlopen_with_fallback("libmutsumi.so", err_buf, sizeof(err_buf));
    if (g_core_dl == NULL) {
        set_last_init_error("load libmutsumi.so failed: %s", err_buf);
        return 0;
    }

    memset(&g_api, 0, sizeof(g_api));
    g_api.create             = dlsym(g_core_dl, "mutsumi_cj_create");
    g_api.start              = dlsym(g_core_dl, "mutsumi_cj_start");
    g_api.reload             = dlsym(g_core_dl, "mutsumi_cj_reload");
    g_api.stop               = dlsym(g_core_dl, "mutsumi_cj_stop");
    g_api.destroy            = dlsym(g_core_dl, "mutsumi_cj_destroy");
    g_api.attach_tun_fd      = dlsym(g_core_dl, "mutsumi_cj_attach_tun_fd");
    g_api.push_packet        = dlsym(g_core_dl, "mutsumi_cj_push_packet");
    g_api.on_network_changed = dlsym(g_core_dl, "mutsumi_cj_on_network_changed");
    g_api.status_json        = dlsym(g_core_dl, "mutsumi_cj_status_json");
    g_api.free_str           = dlsym(g_core_dl, "mutsumi_cj_free_str");
    g_api.set_dns_servers    = dlsym(g_core_dl, "mutsumi_cj_set_dns_servers");

    if (!g_api.create || !g_api.start || !g_api.reload || !g_api.stop || !g_api.destroy ||
        !g_api.attach_tun_fd || !g_api.push_packet || !g_api.on_network_changed ||
        !g_api.status_json || !g_api.free_str || !g_api.set_dns_servers) {
        set_last_init_error("missing one or more mutsumi_cj_* symbols in libmutsumi.so");
        return 0;
    }

    LOGI("libmutsumi.so loaded (all 11 mutsumi_cj_* symbols resolved)");
    return 1;
}

static void json_escape_copy(const char *src, char *dst, size_t dst_cap) {
    size_t j = 0;
    for (size_t i = 0; src[i] != '\0' && j + 2 < dst_cap; ++i) {
        unsigned char c = (unsigned char)src[i];
        if (c == '"' || c == '\\') {
            if (j + 3 >= dst_cap) break;
            dst[j++] = '\\';
            dst[j++] = (char)c;
        } else if (c == '\n' || c == '\r' || c == '\t') {
            dst[j++] = ' ';
        } else if (c >= 32) {
            dst[j++] = (char)c;
        }
    }
    dst[j] = '\0';
}

JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *vm, void *reserved) {
    (void)reserved;
    g_jvm = vm;
    JNIEnv *env = NULL;
    if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6) != JNI_OK) return JNI_ERR;
    jclass cls = (*env)->FindClass(env, "com/clashic/android/ClashicNative");
    if (cls != NULL) {
        g_bridge_cls = (jclass)(*env)->NewGlobalRef(env, cls);
        (*env)->DeleteLocalRef(env, cls);
        g_protect_mid = (*env)->GetStaticMethodID(env, g_bridge_cls, "onProtectFd", "(I)Z");
        g_log_mid = (*env)->GetStaticMethodID(env, g_bridge_cls, "onCoreLog", "(ILjava/lang/String;)V");
    }
    return JNI_VERSION_1_6;
}

JNIEXPORT void JNICALL
Java_com_clashic_android_ClashicNative_nativeSetNativeLibDir(JNIEnv *env, jclass clazz, jstring dir) {
    (void)clazz;
    pthread_mutex_lock(&g_lock);
    if (dir != NULL) {
        const char *s = (*env)->GetStringUTFChars(env, dir, NULL);
        if (s != NULL) {
            snprintf(g_native_lib_dir, sizeof(g_native_lib_dir), "%s", s);
            (*env)->ReleaseStringUTFChars(env, dir, s);
        }
    }
    pthread_mutex_unlock(&g_lock);
}

JNIEXPORT jstring JNICALL
Java_com_clashic_android_ClashicNative_nativeLastInitError(JNIEnv *env, jclass clazz) {
    (void)clazz;
    pthread_mutex_lock(&g_lock);
    jstring out = (*env)->NewStringUTF(env, g_last_init_error);
    pthread_mutex_unlock(&g_lock);
    return out;
}

JNIEXPORT jlong JNICALL
Java_com_clashic_android_ClashicNative_nativeCreate(JNIEnv *env, jclass clazz, jstring homeDir, jboolean lenient) {
    (void)clazz;
    pthread_mutex_lock(&g_lock);
    if (!ensure_mutsumi_loaded_locked()) {
        pthread_mutex_unlock(&g_lock);
        return -1;
    }
    const char *home = homeDir ? (*env)->GetStringUTFChars(env, homeDir, NULL) : "";
    MutsumiOptions opts;
    memset(&opts, 0, sizeof(opts));
    opts.abi_version = 1;
    opts.home_dir = home;
    opts.lenient_mode = lenient ? 1 : 0;
    opts.protect_fd_cb = bridge_protect_fd_cb;
    opts.log_cb = bridge_log_cb;
    jlong id = (jlong)g_api.create(&opts);
    if (homeDir) (*env)->ReleaseStringUTFChars(env, homeDir, home);
    if (id <= 0) {
        set_last_init_error("mutsumi_cj_create returned invalid id=%lld", (long long)id);
    }
    pthread_mutex_unlock(&g_lock);
    return id;
}

JNIEXPORT jint JNICALL
Java_com_clashic_android_ClashicNative_nativeStart(JNIEnv *env, jclass clazz, jlong id, jbyteArray yaml, jlong epoch) {
    (void)clazz;
    if (!g_api.start || yaml == NULL) return -1;
    jsize len = (*env)->GetArrayLength(env, yaml);
    jbyte *ptr = (*env)->GetByteArrayElements(env, yaml, NULL);
    int32_t rc = g_api.start((int64_t)id, (const uint8_t *)ptr, (uint32_t)len, (int64_t)epoch);
    (*env)->ReleaseByteArrayElements(env, yaml, ptr, JNI_ABORT);
    return (jint)rc;
}

JNIEXPORT jint JNICALL
Java_com_clashic_android_ClashicNative_nativeReload(JNIEnv *env, jclass clazz, jlong id, jbyteArray yaml, jlong epoch) {
    (void)clazz;
    if (!g_api.reload || yaml == NULL) return -1;
    jsize len = (*env)->GetArrayLength(env, yaml);
    jbyte *ptr = (*env)->GetByteArrayElements(env, yaml, NULL);
    int32_t rc = g_api.reload((int64_t)id, (const uint8_t *)ptr, (uint32_t)len, (int64_t)epoch);
    (*env)->ReleaseByteArrayElements(env, yaml, ptr, JNI_ABORT);
    return (jint)rc;
}

JNIEXPORT jint JNICALL
Java_com_clashic_android_ClashicNative_nativeStop(JNIEnv *env, jclass clazz, jlong id, jlong epoch, jint timeoutMs) {
    (void)env; (void)clazz;
    if (!g_api.stop) return -1;
    return (jint)g_api.stop((int64_t)id, (int64_t)epoch, (int32_t)timeoutMs);
}

JNIEXPORT void JNICALL
Java_com_clashic_android_ClashicNative_nativeDestroy(JNIEnv *env, jclass clazz, jlong id) {
    (void)env; (void)clazz;
    if (g_api.destroy) g_api.destroy((int64_t)id);
}

JNIEXPORT jint JNICALL
Java_com_clashic_android_ClashicNative_nativeAttachTunFd(JNIEnv *env, jclass clazz, jlong id, jint fd, jint mtu, jlong epoch) {
    (void)env; (void)clazz;
    if (!g_api.attach_tun_fd) return -1;
    return (jint)g_api.attach_tun_fd((int64_t)id, (int32_t)fd, (int32_t)mtu, (int64_t)epoch);
}

JNIEXPORT jint JNICALL
Java_com_clashic_android_ClashicNative_nativeOnNetworkChanged(JNIEnv *env, jclass clazz, jlong id) {
    (void)env; (void)clazz;
    if (!g_api.on_network_changed) return -1;
    return (jint)g_api.on_network_changed((int64_t)id);
}

JNIEXPORT jint JNICALL
Java_com_clashic_android_ClashicNative_nativeSetDnsServers(JNIEnv *env, jclass clazz, jstring csv) {
    (void)clazz;
    if (!g_api.set_dns_servers) return -1;
    const char *s = csv ? (*env)->GetStringUTFChars(env, csv, NULL) : "";
    int32_t rc = g_api.set_dns_servers(s);
    if (csv) (*env)->ReleaseStringUTFChars(env, csv, s);
    return (jint)rc;
}

JNIEXPORT jstring JNICALL
Java_com_clashic_android_ClashicNative_nativeStatusJson(JNIEnv *env, jclass clazz, jlong id) {
    (void)clazz;
    if (!g_api.status_json || !g_api.free_str || id <= 0) {
        char esc[512];
        char buf[640];
        pthread_mutex_lock(&g_lock);
        json_escape_copy(g_last_init_error, esc, sizeof(esc));
        pthread_mutex_unlock(&g_lock);
        snprintf(buf, sizeof(buf), "{\"state\":\"%s\",\"last_error\":\"%s\"}",
                 (!g_api.status_json || !g_api.free_str) ? "unloaded" : "invalid_session", esc);
        return (*env)->NewStringUTF(env, buf);
    }
    char *s = g_api.status_json((int64_t)id);
    if (s == NULL) return (*env)->NewStringUTF(env, "{}");
    jstring out = (*env)->NewStringUTF(env, s);
    g_api.free_str(s);
    return out;
}
