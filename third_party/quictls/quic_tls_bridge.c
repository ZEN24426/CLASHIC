// OpenSSL QUIC-TLS shim for the Cangjie QUIC transport.
// OpenSSL owns TLS 1.3; Cangjie owns QUIC packets/frames/streams.
#include <openssl/ssl.h>
#include <openssl/core_dispatch.h>
#include <openssl/err.h>
#include <openssl/x509v3.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#endif

#ifdef _WIN32
#define QH_TLS_API __declspec(dllexport)
#else
#define QH_TLS_API __attribute__((visibility("default")))
#endif

#if defined(_MSC_VER)
#define QH_TLS_THREAD_LOCAL __declspec(thread)
#else
#define QH_TLS_THREAD_LOCAL __thread
#endif

#define QH_TLS_MAX_BUF_BYTES ((size_t)4 * 1024 * 1024)

typedef struct {
    uint32_t level;
    uint32_t dir;
    size_t len;
    unsigned char data[64];
} qh_secret;

typedef struct qh_tls {
    SSL_CTX *ctx;
    SSL *ssl;
    unsigned char *in;
    size_t in_len, in_cap, in_off;
    unsigned char *out;
    size_t out_len, out_cap;
    qh_secret secrets[8];
    int secret_count;
    unsigned char *peer_params;
    size_t peer_params_len;
    int done;
    int alert;
} qh_tls;

static int grow(unsigned char **p, size_t *cap, size_t need) {
    if (*cap >= need) return 1;
    if (need > QH_TLS_MAX_BUF_BYTES) return 0;
    size_t n = *cap ? *cap : 4096;
    while (n < need) {
        if (n > QH_TLS_MAX_BUF_BYTES / 2) {
            n = QH_TLS_MAX_BUF_BYTES;
            break;
        }
        n *= 2;
    }
    if (n > QH_TLS_MAX_BUF_BYTES) n = QH_TLS_MAX_BUF_BYTES;
    unsigned char *q = (unsigned char *)realloc(*p, n);
    if (!q) return 0;
    *p = q; *cap = n; return 1;
}

static int cb_crypto_send(SSL *s, const unsigned char *buf, size_t len, size_t *consumed, void *arg) {
    (void)s;
    qh_tls *t = (qh_tls *)arg;
    if (!t) return 0;
    if (len > QH_TLS_MAX_BUF_BYTES || t->out_len > QH_TLS_MAX_BUF_BYTES - len) return 0;
    if (!grow(&t->out, &t->out_cap, t->out_len + len)) return 0;
    memcpy(t->out + t->out_len, buf, len);
    t->out_len += len;
    *consumed = len;
    return 1;
}

static int cb_crypto_recv_rcd(SSL *s, const unsigned char **buf, size_t *bytes_read, void *arg) {
    (void)s;
    qh_tls *t = (qh_tls *)arg;
    if (t->in_off >= t->in_len) {
        *buf = NULL;
        *bytes_read = 0;
        return 1;
    }
    *buf = t->in + t->in_off;
    *bytes_read = t->in_len - t->in_off;
    return 1;
}

static int cb_crypto_release_rcd(SSL *s, size_t bytes_read, void *arg) {
    (void)s;
    qh_tls *t = (qh_tls *)arg;
    t->in_off += bytes_read;
    if (t->in_off >= t->in_len) { t->in_off = 0; t->in_len = 0; }
    return 1;
}

static int cb_yield_secret(SSL *s, uint32_t level, int direction, const unsigned char *secret,
                           size_t secret_len, void *arg) {
    (void)s;
    qh_tls *t = (qh_tls *)arg;
    if (t->secret_count >= 8 || secret_len > sizeof(t->secrets[0].data)) return 0;
    qh_secret *q = &t->secrets[t->secret_count++];
    q->level = level; q->dir = (uint32_t)direction; q->len = secret_len;
    memcpy(q->data, secret, secret_len);
    return 1;
}

static int cb_got_transport_params(SSL *s, const unsigned char *params, size_t params_len, void *arg) {
    (void)s;
    qh_tls *t = (qh_tls *)arg;
    unsigned char *q = (unsigned char *)malloc(params_len ? params_len : 1);
    if (!q) return 0;
    memcpy(q, params, params_len);
    free(t->peer_params);
    t->peer_params = q; t->peer_params_len = params_len;
    return 1;
}

static int cb_alert(SSL *s, unsigned char alert_code, void *arg) {
    (void)s;
    qh_tls *t = (qh_tls *)arg;
    t->alert = (int)alert_code;
    return 1;
}

static const OSSL_DISPATCH qtdis[] = {
    { OSSL_FUNC_SSL_QUIC_TLS_CRYPTO_SEND, (void (*)(void))cb_crypto_send },
    { OSSL_FUNC_SSL_QUIC_TLS_CRYPTO_RECV_RCD, (void (*)(void))cb_crypto_recv_rcd },
    { OSSL_FUNC_SSL_QUIC_TLS_CRYPTO_RELEASE_RCD, (void (*)(void))cb_crypto_release_rcd },
    { OSSL_FUNC_SSL_QUIC_TLS_YIELD_SECRET, (void (*)(void))cb_yield_secret },
    { OSSL_FUNC_SSL_QUIC_TLS_GOT_TRANSPORT_PARAMS, (void (*)(void))cb_got_transport_params },
    { OSSL_FUNC_SSL_QUIC_TLS_ALERT, (void (*)(void))cb_alert },
    { 0, NULL }
};

static int qh_is_ip_literal(const char *raw, char *out, size_t out_cap) {
    if (!raw || !*raw || out_cap == 0) return 0;
    size_t n = strlen(raw);
    const char *start = raw;
    if (n > 2 && raw[0] == '[' && raw[n - 1] == ']') {
        start = raw + 1;
        n -= 2;
    }
    if (n == 0 || n >= out_cap) return 0;
    memcpy(out, start, n);
    out[n] = '\0';
    unsigned char buf[16];
    if (inet_pton(AF_INET, out, buf) == 1) return 1;
    if (inet_pton(AF_INET6, out, buf) == 1) return 1;
    return 0;
}

static int qh_load_ca_pem_into_ctx(SSL_CTX *ctx, const char *ca_pem, size_t ca_pem_len) {
    if (!ctx || !ca_pem || ca_pem_len == 0 || ca_pem_len > QH_TLS_MAX_BUF_BYTES) {
        return -1;
    }
    BIO *bio = BIO_new_mem_buf(ca_pem, (int)ca_pem_len);
    if (!bio) {
        return -1;
    }
    X509_STORE *store = SSL_CTX_get_cert_store(ctx);
    if (!store) {
        BIO_free(bio);
        return -1;
    }
    ERR_clear_error();
    int loaded = 0;
    for (;;) {
        X509 *cert = PEM_read_bio_X509(bio, NULL, NULL, NULL);
        if (!cert) {
            break;
        }
        int r = X509_STORE_add_cert(store, cert);
        X509_free(cert);
        if (r == 1) {
            loaded++;
        } else {
            unsigned long e = ERR_peek_last_error();
            if (ERR_GET_REASON(e) == X509_R_CERT_ALREADY_IN_HASH_TABLE) {
                ERR_clear_error();
                loaded++;
            } else {
                BIO_free(bio);
                ERR_clear_error();
                return -1;
            }
        }
    }
    BIO_free(bio);
    ERR_clear_error();
    return loaded > 0 ? 0 : -1;
}

QH_TLS_API void *qh_tls_new_client_with_ca(const char *server_name, const char *alpn, int verify,
                                            const char *ca_pem, size_t ca_pem_len) {
    qh_tls *t = (qh_tls *)calloc(1, sizeof(*t));
    if (!t) return NULL;
    t->ctx = SSL_CTX_new(TLS_client_method());
    if (!t->ctx) { free(t); return NULL; }
    SSL_CTX_set_min_proto_version(t->ctx, TLS1_3_VERSION);
    /* Cangjie QUIC currently implements the AES-128-GCM packet protection suite. */
    SSL_CTX_set_ciphersuites(t->ctx, "TLS_AES_128_GCM_SHA256");
    /* Keep ClientHello inside a single QUIC Initial datagram (no PQ hybrid). */
    SSL_CTX_set1_groups_list(t->ctx, "X25519:P-256");
    if (verify) {
        SSL_CTX_set_verify(t->ctx, SSL_VERIFY_PEER, NULL);
        SSL_CTX_set_default_verify_paths(t->ctx);
        const char *ca_file = getenv("SSL_CERT_FILE");
        if (ca_file && *ca_file) {
            (void)SSL_CTX_load_verify_locations(t->ctx, ca_file, NULL);
        }
        if (ca_pem && ca_pem_len > 0) {
            if (qh_load_ca_pem_into_ctx(t->ctx, ca_pem, ca_pem_len) < 0) {
                SSL_CTX_free(t->ctx);
                free(t);
                return NULL;
            }
        }
    } else {
        SSL_CTX_set_verify(t->ctx, SSL_VERIFY_NONE, NULL);
    }
    t->ssl = SSL_new(t->ctx);
    if (!t->ssl) { SSL_CTX_free(t->ctx); free(t); return NULL; }
    SSL_set_connect_state(t->ssl);
    if (server_name && *server_name) {
        char clean_ip[128];
        if (qh_is_ip_literal(server_name, clean_ip, sizeof(clean_ip))) {
            if (verify) {
                X509_VERIFY_PARAM *param = SSL_get0_param(t->ssl);
                if (param) (void)X509_VERIFY_PARAM_set1_ip_asc(param, clean_ip);
            }
        } else {
            SSL_set_tlsext_host_name(t->ssl, server_name);
            if (verify) {
                X509_VERIFY_PARAM *vpm = SSL_get0_param(t->ssl);
                if (!vpm || X509_VERIFY_PARAM_set1_host(vpm, server_name, 0) != 1) {
                    SSL_free(t->ssl); SSL_CTX_free(t->ctx); free(t); return NULL;
                }
            }
        }
    }
    if (alpn && *alpn) {
        unsigned char wire[256];
        size_t n = strlen(alpn);
        if (n > 255) n = 255;
        wire[0] = (unsigned char)n;
        memcpy(wire + 1, alpn, n);
        SSL_set_alpn_protos(t->ssl, wire, (unsigned int)(n + 1));
    }
    if (!SSL_set_quic_tls_cbs(t->ssl, qtdis, t)) {
        SSL_free(t->ssl); SSL_CTX_free(t->ctx); free(t); return NULL;
    }
    return t;
}

QH_TLS_API void *qh_tls_new_client(const char *server_name, const char *alpn, int verify) {
    return qh_tls_new_client_with_ca(server_name, alpn, verify, NULL, 0);
}

QH_TLS_API void *qh_tls_new_server(const char *cert_file, const char *key_file, const char *alpn,
                              const char *client_ca_file, int require_client_cert) {
    (void)cert_file;
    (void)key_file;
    (void)alpn;
    (void)client_ca_file;
    (void)require_client_cert;
    return NULL;
}

QH_TLS_API void *qh_tls_new_server_pem(const char *cert_pem, const char *key_pem, const char *alpn,
                                  const char *client_ca_pem, int require_client_cert) {
    (void)cert_pem;
    (void)key_pem;
    (void)alpn;
    (void)client_ca_pem;
    (void)require_client_cert;
    return NULL;
}

QH_TLS_API int qh_tls_set_transport_params(void *handle, const unsigned char *params, size_t len) {
    qh_tls *t = (qh_tls *)handle;
    if (!t || !t->ssl) return 0;
    if (len > 0 && !params) return 0;
    return SSL_set_quic_tls_transport_params(t->ssl, params, len) == 1;
}

QH_TLS_API int qh_tls_export_keying_material(void *handle, const unsigned char *label,
                                             size_t label_len, const unsigned char *context,
                                             size_t context_len, int use_context,
                                             unsigned char *out, size_t out_len) {
    qh_tls *t = (qh_tls *)handle;
    if (!t || !t->ssl || !label || !out || out_len == 0) return 0;
    return SSL_export_keying_material(
        t->ssl, out, out_len, (const char *)label, label_len,
        context, context_len, use_context ? 1 : 0) == 1;
}

QH_TLS_API int qh_tls_handshake(void *handle) {
    qh_tls *t = (qh_tls *)handle;
    if (!t || !t->ssl) return -1;
    ERR_clear_error();
    int r = SSL_do_handshake(t->ssl);
    if (r == 1) { t->done = 1; return 1; }
    int e = SSL_get_error(t->ssl, r);
    if (e == SSL_ERROR_WANT_READ || e == SSL_ERROR_WANT_WRITE) return 0;
    return -1;
}

// Feed CRYPTO stream bytes (already reassembled in order) then drive handshake.
QH_TLS_API int qh_tls_feed(void *handle, const unsigned char *data, size_t len) {
    qh_tls *t = (qh_tls *)handle;
    if (!t || !t->ssl) return -1;
    if (len > 0 && !data) return -1;
    if (t->in_off > 0) {
        size_t remain = t->in_len - t->in_off;
        if (remain > 0) memmove(t->in, t->in + t->in_off, remain);
        t->in_len = remain;
        t->in_off = 0;
    }
    if (len > QH_TLS_MAX_BUF_BYTES || t->in_len > QH_TLS_MAX_BUF_BYTES - len) return -1;
    if (!grow(&t->in, &t->in_cap, t->in_len + len)) return -1;
    if (len > 0) memcpy(t->in + t->in_len, data, len);
    t->in_len += len;
    return qh_tls_handshake(t);
}

// Copy pending handshake bytes into a caller-freed malloc buffer.
QH_TLS_API int qh_tls_take_crypto(void *handle, unsigned char **out, size_t *out_len) {
    qh_tls *t = (qh_tls *)handle;
    if (!t || !out || !out_len) return 0;
    *out = NULL; *out_len = 0;
    if (t->out_len == 0) return 1;
    unsigned char *q = (unsigned char *)malloc(t->out_len);
    if (!q) return 0;
    memcpy(q, t->out, t->out_len);
    *out = q; *out_len = t->out_len;
    t->out_len = 0;
    return 1;
}

QH_TLS_API int qh_tls_take_secret(void *handle, uint32_t *level, uint32_t *dir, unsigned char *secret,
                                 size_t cap, size_t *secret_len) {
    qh_tls *t = (qh_tls *)handle;
    if (!t || !level || !dir || !secret || !secret_len || t->secret_count == 0) return 0;
    qh_secret *q = &t->secrets[0];
    if (q->len > cap) return 0;
    *level = q->level; *dir = q->dir; *secret_len = q->len;
    memcpy(secret, q->data, q->len);
    memmove(&t->secrets[0], &t->secrets[1], sizeof(qh_secret) * (size_t)(t->secret_count - 1));
    t->secret_count--;
    return 1;
}

QH_TLS_API int qh_tls_take_peer_params(void *handle, unsigned char **out, size_t *out_len) {
    qh_tls *t = (qh_tls *)handle;
    if (!t || !out || !out_len) return 0;
    *out = t->peer_params; *out_len = t->peer_params_len;
    t->peer_params = NULL; t->peer_params_len = 0;
    return 1;
}

QH_TLS_API int qh_tls_is_done(void *handle) { return handle ? ((qh_tls *)handle)->done : 0; }
QH_TLS_API int qh_tls_alert_code(void *handle) { return handle ? ((qh_tls *)handle)->alert : 0; }
QH_TLS_API void qh_tls_free_crypto(unsigned char *p) { free(p); }

QH_TLS_API void qh_tls_free(void *handle) {
    qh_tls *t = (qh_tls *)handle;
    if (!t) return;
    if (t->ssl) SSL_free(t->ssl);
    if (t->ctx) SSL_CTX_free(t->ctx);
    free(t->in); free(t->out); free(t->peer_params); free(t);
}

QH_TLS_API const char *qh_tls_last_error(void) {
    static QH_TLS_THREAD_LOCAL char buf[256];
    unsigned long e = ERR_get_error();
    if (e == 0) return "";
    ERR_error_string_n(e, buf, sizeof(buf));
    return buf;
}
