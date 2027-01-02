#ifndef MUTSUMI_EMBED_H
#define MUTSUMI_EMBED_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define MUTSUMI_EMBED_ABI_VERSION 1

typedef struct mutsumi_handle mutsumi_handle_t;

typedef int32_t (*mutsumi_protect_fd_cb)(int32_t fd, void* user_ctx);
typedef int32_t (*mutsumi_packet_write_cb)(const uint8_t* buf, uint32_t len, void* user_ctx);
typedef void    (*mutsumi_log_cb)(int32_t level, const char* msg, void* user_ctx);

typedef struct mutsumi_options {
    uint32_t                abi_version;
    uint32_t                _pad;
    const char*             home_dir;
    const char*             ca_pem;
    int32_t                 low_memory;
    int32_t                 lenient_mode;
    mutsumi_protect_fd_cb   protect_fd_cb;
    mutsumi_packet_write_cb packet_write_cb;
    mutsumi_log_cb          log_cb;
    void*                   user_ctx;
} mutsumi_options_t;

mutsumi_handle_t* mutsumi_create(const mutsumi_options_t* opts);
int32_t mutsumi_start(mutsumi_handle_t* h, const char* yaml, uint32_t len, int64_t epoch);
int32_t mutsumi_reload(mutsumi_handle_t* h, const char* yaml, uint32_t len, int64_t epoch);
int32_t mutsumi_stop(mutsumi_handle_t* h, int64_t epoch, int32_t timeout_ms);
void    mutsumi_destroy(mutsumi_handle_t* h);
int32_t mutsumi_attach_tun_fd(mutsumi_handle_t* h, int32_t fd, int32_t mtu, int64_t epoch);
int32_t mutsumi_push_packet(mutsumi_handle_t* h, const uint8_t* buf, uint32_t len);
int32_t mutsumi_on_network_changed(mutsumi_handle_t* h);
char*   mutsumi_status_json(mutsumi_handle_t* h);
void    mutsumi_free_str(char* ptr);

extern int64_t mutsumi_cj_create(const mutsumi_options_t* opts);
extern int32_t mutsumi_cj_start(int64_t id, const char* yaml, uint32_t len, int64_t epoch);
extern int32_t mutsumi_cj_reload(int64_t id, const char* yaml, uint32_t len, int64_t epoch);
extern int32_t mutsumi_cj_stop(int64_t id, int64_t epoch, int32_t timeout_ms);
extern void    mutsumi_cj_destroy(int64_t id);
extern int32_t mutsumi_cj_attach_tun_fd(int64_t id, int32_t fd, int32_t mtu, int64_t epoch);
extern int32_t mutsumi_cj_push_packet(int64_t id, const uint8_t* buf, uint32_t len);
extern int32_t mutsumi_cj_on_network_changed(int64_t id);
extern char*   mutsumi_cj_status_json(int64_t id);
extern void    mutsumi_cj_free_str(char* ptr);
/* 11th C ABI symbol (v2.0.0 kernel, cabi.cj:142). Optional: legacy cores may
   not export it, so the bridge resolves it via dlsym without blocking startup. */
extern int32_t mutsumi_cj_set_dns_servers(const char* csv);

#ifdef __cplusplus
}
#endif

#endif