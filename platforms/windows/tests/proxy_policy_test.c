#include "../proxy_policy.h"
#include <stdio.h>

static int g_checks = 0;
static int g_failed = 0;

#define CHECK_TRUE(expr) do { \
    g_checks++; \
    if (!(expr)) { g_failed++; printf("FAIL line %d: %s\n", __LINE__, #expr); } \
} while (0)

int main(void) {
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.1:1") == 1);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.1:17890") == 1);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.1:65535") == 1);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.1:080") == 1);

    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(NULL) == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.1") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.1:") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.1:0") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.1:000") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.1:65536") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.1:999999999999") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.1:17890abc") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.1:17890 ") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.1: 17890") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.1:+17890") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.1:-1") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.1:17890,10.0.0.1:8080") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.1:17890;") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.2:17890") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"127.0.0.10:17890") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"localhost:17890") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"192.168.1.2:7890") == 0);
    CHECK_TRUE(proxy_policy_is_loopback_proxy_server(L"http://127.0.0.1:17890") == 0);

    CHECK_TRUE(proxy_policy_ctrl_is_shutdown_event(0) == 1);
    CHECK_TRUE(proxy_policy_ctrl_is_shutdown_event(1) == 1);
    CHECK_TRUE(proxy_policy_ctrl_is_shutdown_event(2) == 1);
    CHECK_TRUE(proxy_policy_ctrl_is_shutdown_event(5) == 1);
    CHECK_TRUE(proxy_policy_ctrl_is_shutdown_event(6) == 1);
    CHECK_TRUE(proxy_policy_ctrl_is_shutdown_event(3) == 0);
    CHECK_TRUE(proxy_policy_ctrl_is_shutdown_event(4) == 0);
    CHECK_TRUE(proxy_policy_ctrl_is_shutdown_event(7) == 0);
    CHECK_TRUE(proxy_policy_ctrl_is_shutdown_event(4294967295UL) == 0);

    printf("proxy_policy_test: checks=%d failed=%d\n", g_checks, g_failed);
    return g_failed == 0 ? 0 : 1;
}
