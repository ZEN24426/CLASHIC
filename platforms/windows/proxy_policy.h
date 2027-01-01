#ifndef CLASHIC_PROXY_POLICY_H
#define CLASHIC_PROXY_POLICY_H

/* Pure policy helpers for Windows system-proxy lifecycle; no Win32 headers so the
 * same logic is unit-testable on non-Windows hosts. Values mirror Win32 CTRL_*. */
#include <stddef.h>

#define PP_CTRL_C_EVENT         0UL
#define PP_CTRL_BREAK_EVENT     1UL
#define PP_CTRL_CLOSE_EVENT     2UL
#define PP_CTRL_LOGOFF_EVENT    5UL
#define PP_CTRL_SHUTDOWN_EVENT  6UL

static inline int proxy_policy_is_loopback_proxy_server(const wchar_t *srv) {
    static const wchar_t prefix[] = L"127.0.0.1:";
    size_t i = 0;
    unsigned long port = 0;
    if (!srv) return 0;
    for (i = 0; prefix[i] != L'\0'; i++) {
        if (srv[i] != prefix[i]) return 0;
    }
    if (srv[i] < L'0' || srv[i] > L'9') return 0;
    while (srv[i] >= L'0' && srv[i] <= L'9') {
        port = port * 10UL + (unsigned long)(srv[i] - L'0');
        if (port > 65535UL) return 0;
        i++;
    }
    if (srv[i] != L'\0') return 0;
    return (port >= 1UL && port <= 65535UL) ? 1 : 0;
}

static inline int proxy_policy_ctrl_is_shutdown_event(unsigned long ctrl_type) {
    switch (ctrl_type) {
        case PP_CTRL_C_EVENT:
        case PP_CTRL_BREAK_EVENT:
        case PP_CTRL_CLOSE_EVENT:
        case PP_CTRL_LOGOFF_EVENT:
        case PP_CTRL_SHUTDOWN_EVENT:
            return 1;
        default:
            return 0;
    }
}

#endif /* CLASHIC_PROXY_POLICY_H */
