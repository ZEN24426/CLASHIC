#ifndef MUTSUMI_RUNTIME_JNI_H
#define MUTSUMI_RUNTIME_JNI_H

#include <jni.h>
#include <stdint.h>
#include "mutsumi_embed.h"

#ifdef __cplusplus
extern "C" {
#endif

/* JNI bridge contract aligned with the 11-symbol mutsumi_cj_* C ABI in mutsumi_embed.h.
 * The native library dlopen()s libclashic_core.so and resolves these symbols via dlsym;
 * it must not link the core directly and must not add or remove ABI symbols. */
typedef int64_t (*mutsumi_cj_create_fn)(const mutsumi_options_t* opts);
typedef int32_t (*mutsumi_cj_start_fn)(int64_t id, const char* yaml, uint32_t len, int64_t epoch);
typedef int32_t (*mutsumi_cj_reload_fn)(int64_t id, const char* yaml, uint32_t len, int64_t epoch);
typedef int32_t (*mutsumi_cj_stop_fn)(int64_t id, int64_t epoch, int32_t timeout_ms);
typedef void (*mutsumi_cj_destroy_fn)(int64_t id);
typedef int32_t (*mutsumi_cj_attach_tun_fd_fn)(int64_t id, int32_t fd, int32_t mtu, int64_t epoch);
typedef int32_t (*mutsumi_cj_push_packet_fn)(int64_t id, const uint8_t* buf, uint32_t len);
typedef int32_t (*mutsumi_cj_on_network_changed_fn)(int64_t id);
typedef char* (*mutsumi_cj_status_json_fn)(int64_t id);
typedef void (*mutsumi_cj_free_str_fn)(char* ptr);
typedef int32_t (*mutsumi_cj_set_dns_servers_fn)(const char* csv);

typedef struct mutsumi_jni_api {
    mutsumi_cj_create_fn create;
    mutsumi_cj_start_fn start;
    mutsumi_cj_reload_fn reload;
    mutsumi_cj_stop_fn stop;
    mutsumi_cj_destroy_fn destroy;
    mutsumi_cj_attach_tun_fd_fn attach_tun_fd;
    mutsumi_cj_push_packet_fn push_packet;
    mutsumi_cj_on_network_changed_fn on_network_changed;
    mutsumi_cj_status_json_fn status_json;
    mutsumi_cj_free_str_fn free_str;
    mutsumi_cj_set_dns_servers_fn set_dns_servers;
} mutsumi_jni_api_t;

JNIEXPORT jlong JNICALL Java_com_clashic_mutsumi_runtime_MutsumiRuntime_nativeCreateSession(
    JNIEnv* env, jobject thiz, jstring home_dir, jboolean low_memory, jboolean lenient_mode);
JNIEXPORT jint JNICALL Java_com_clashic_mutsumi_runtime_MutsumiRuntime_nativeStart(
    JNIEnv* env, jobject thiz, jlong id, jstring config_text, jlong epoch);
JNIEXPORT jint JNICALL Java_com_clashic_mutsumi_runtime_MutsumiRuntime_nativeReload(
    JNIEnv* env, jobject thiz, jlong id, jstring config_text, jlong epoch);
JNIEXPORT jint JNICALL Java_com_clashic_mutsumi_runtime_MutsumiRuntime_nativeStop(
    JNIEnv* env, jobject thiz, jlong id, jlong epoch, jint timeout_ms);
JNIEXPORT void JNICALL Java_com_clashic_mutsumi_runtime_MutsumiRuntime_nativeDestroy(
    JNIEnv* env, jobject thiz, jlong id);
JNIEXPORT jint JNICALL Java_com_clashic_mutsumi_runtime_MutsumiRuntime_nativeAttachTunFd(
    JNIEnv* env, jobject thiz, jlong id, jint fd, jint mtu, jlong epoch);
JNIEXPORT jint JNICALL Java_com_clashic_mutsumi_runtime_MutsumiRuntime_nativeOnNetworkChanged(
    JNIEnv* env, jobject thiz, jlong id);
JNIEXPORT jstring JNICALL Java_com_clashic_mutsumi_runtime_MutsumiRuntime_nativeStatusJson(
    JNIEnv* env, jobject thiz, jlong id);
JNIEXPORT jint JNICALL Java_com_clashic_mutsumi_runtime_MutsumiRuntime_nativeSetDnsServers(
    JNIEnv* env, jobject thiz, jstring csv);
JNIEXPORT jlong JNICALL Java_com_clashic_mutsumi_runtime_MutsumiRuntime_nativeShrinkMemory(
    JNIEnv* env, jobject thiz);

#ifdef __cplusplus
}
#endif

#endif
