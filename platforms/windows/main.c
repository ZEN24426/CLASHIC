#define _WIN32_WINNT 0x0A00
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <winhttp.h>
#include <shellapi.h>

/* Declare the single WinINET API we use directly to avoid wininet.h/winhttp.h typedef clashes. */
#define INTERNET_OPTION_REFRESH          37
#define INTERNET_OPTION_SETTINGS_CHANGED 39
BOOL WINAPI InternetSetOptionW(HINTERNET hInternet, DWORD dwOption, LPVOID lpBuffer, DWORD dwBufferLength);
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <ctype.h>
#include "ca_export.h"
#include "proxy_policy.h"
#include "ui_html_gen.h"

#define PP_ASSERT_CONST(cond, tag) typedef char pp_assert_##tag[(cond) ? 1 : -1]
PP_ASSERT_CONST(PP_CTRL_C_EVENT == CTRL_C_EVENT, ctrl_c);
PP_ASSERT_CONST(PP_CTRL_BREAK_EVENT == CTRL_BREAK_EVENT, ctrl_break);
PP_ASSERT_CONST(PP_CTRL_CLOSE_EVENT == CTRL_CLOSE_EVENT, ctrl_close);
PP_ASSERT_CONST(PP_CTRL_LOGOFF_EVENT == CTRL_LOGOFF_EVENT, ctrl_logoff);
PP_ASSERT_CONST(PP_CTRL_SHUTDOWN_EVENT == CTRL_SHUTDOWN_EVENT, ctrl_shutdown);

#define swprintf _snwprintf

#define WM_TRAYICON       (WM_USER + 1)
#define ID_TRAY_OPEN      1001
#define ID_TRAY_PROXY     1002
#define ID_TRAY_RELOAD    1003
#define ID_TRAY_DATADIR   1004
#define ID_TRAY_EXIT      1005

static const char *DEFAULT_YAML =
    "mixed-port: 17890\n"
    "external-controller: 127.0.0.1:19090\n"
    "allow-lan: false\n"
    "mode: rule\n"
    "log-level: info\n"
    "proxies: []\n"
    "proxy-groups: []\n"
    "rules:\n"
    "  - MATCH,DIRECT\n";

static const wchar_t *REG_INET_SETTINGS =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings";
static const wchar_t *PROXY_OVERRIDE =
    L"localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;172.21.*;172.22.*;172.23.*;172.24.*;172.25.*;172.26.*;172.27.*;172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;<local>";

static CRITICAL_SECTION g_lock;
static wchar_t g_exe_dir[MAX_PATH];
static wchar_t g_data_dir[MAX_PATH];
static wchar_t g_cfg_path[MAX_PATH];
static wchar_t g_sub_path[MAX_PATH];
static wchar_t g_core_exe[MAX_PATH];
static HANDLE  g_job = NULL;
static PROCESS_INFORMATION g_core_pi;
static BOOL    g_core_running = FALSE;
static BOOL    g_headless = FALSE;
static BOOL    g_sysproxy_on = FALSE;
static volatile LONG g_proxy_restore_done = 0;
static volatile LONG g_running = 1;
static int     g_mixed_port = 17890;
static char    g_ctrl_host[64] = "127.0.0.1";
static int     g_ctrl_port = 19090;
static int     g_ui_port = 0;
static SOCKET  g_listen_sock = INVALID_SOCKET;
static HWND    g_hwnd = NULL;
static NOTIFYICONDATAW g_nid;

/* ---------- Helpers ---------- */

static void trim_ws(char *s) {
    size_t n = strlen(s);
    while (n > 0 && (s[n - 1] == ' ' || s[n - 1] == '\t' || s[n - 1] == '\r' || s[n - 1] == '\n'))
        s[--n] = '\0';
    char *p = s;
    while (*p == ' ' || *p == '\t') p++;
    if (p != s) memmove(s, p, strlen(p) + 1);
}

static char *read_file_all(const wchar_t *path, size_t *out_len) {
    HANDLE h = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE,
                           NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) return NULL;
    LARGE_INTEGER sz;
    if (!GetFileSizeEx(h, &sz) || sz.QuadPart < 0 || sz.QuadPart > 16 * 1024 * 1024) {
        CloseHandle(h);
        return NULL;
    }
    size_t len = (size_t)sz.QuadPart;
    char *buf = (char *)malloc(len + 1);
    if (!buf) { CloseHandle(h); return NULL; }
    DWORD got = 0, total = 0;
    while (total < len) {
        if (!ReadFile(h, buf + total, (DWORD)(len - total), &got, NULL) || got == 0) break;
        total += got;
    }
    CloseHandle(h);
    buf[total] = '\0';
    if (out_len) *out_len = total;
    return buf;
}

static BOOL write_file_nobom(const wchar_t *path, const char *data, size_t len) {
    /* Strip UTF-8 BOM if present */
    if (len >= 3 && (unsigned char)data[0] == 0xEF &&
        (unsigned char)data[1] == 0xBB && (unsigned char)data[2] == 0xBF) {
        data += 3;
        len -= 3;
    }
    HANDLE h = CreateFileW(path, GENERIC_WRITE, FILE_SHARE_READ,
                           NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) return FALSE;
    DWORD written = 0, total = 0;
    BOOL ok = TRUE;
    while (total < len) {
        if (!WriteFile(h, data + total, (DWORD)(len - total), &written, NULL)) { ok = FALSE; break; }
        total += written;
    }
    CloseHandle(h);
    return ok;
}

static BOOL write_file_atomic_nobom(const wchar_t *path, const char *data, size_t len) {
    wchar_t tmp[MAX_PATH];
    _snwprintf(tmp, MAX_PATH, L"%s.tmp", path);
    tmp[MAX_PATH - 1] = L'\0';
    if (!write_file_nobom(tmp, data, len)) return FALSE;
    if (!MoveFileExW(tmp, path, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        DeleteFileW(tmp);
        return FALSE;
    }
    return TRUE;
}

static void json_escape(const char *in, char *out, size_t out_sz) {
    size_t j = 0;
    for (size_t i = 0; in && in[i] && j + 2 < out_sz; i++) {
        unsigned char c = (unsigned char)in[i];
        if (c == '"' || c == '\\') { out[j++] = '\\'; out[j++] = (char)c; }
        else if (c == '\r' || c == '\n' || c == '\t') { out[j++] = ' '; }
        else if (c >= 0x20) { out[j++] = (char)c; }
    }
    out[j] = '\0';
}

static BOOL extract_url_from_body(const char *body, char *out_url, size_t out_sz) {
    if (!body || !out_url || out_sz == 0) return FALSE;
    char tmp[2048];
    strncpy(tmp, body, sizeof(tmp) - 1);
    tmp[sizeof(tmp) - 1] = '\0';
    trim_ws(tmp);
    const char *u = tmp;
    if (tmp[0] == '{') {
        const char *k = strstr(tmp, "\"url\"");
        if (!k) return FALSE;
        k = strchr(k + 5, ':');
        if (!k) return FALSE;
        k++;
        while (*k == ' ' || *k == '\t' || *k == '\r' || *k == '\n') k++;
        if (*k != '"') return FALSE;
        k++;
        size_t i = 0;
        while (k[i] && k[i] != '"' && i + 1 < out_sz) {
            if (k[i] == '\\' && k[i + 1]) { i++; }
            out_url[i] = k[i];
            i++;
        }
        out_url[i] = '\0';
    } else {
        strncpy(out_url, u, out_sz - 1);
        out_url[out_sz - 1] = '\0';
        trim_ws(out_url);
    }
    return (strncmp(out_url, "http://", 7) == 0 || strncmp(out_url, "https://", 8) == 0);
}

static BOOL is_html_payload(const char *data, size_t len) {
    size_t i = 0;
    if (len >= 3 && (unsigned char)data[0] == 0xEF &&
        (unsigned char)data[1] == 0xBB && (unsigned char)data[2] == 0xBF) i = 3;
    while (i < len && (data[i] == ' ' || data[i] == '\t' || data[i] == '\r' || data[i] == '\n')) i++;
    size_t rem = len - i;
    if (rem >= 9 && _strnicmp(data + i, "<!DOCTYPE", 9) == 0) return TRUE;
    if (rem >= 5 && _strnicmp(data + i, "<html", 5) == 0) return TRUE;
    return FALSE;
}

static BOOL winhttp_fetch_sub(const char *url_utf8, char **out_body, size_t *out_len, char *err_buf, size_t err_sz) {
    *out_body = NULL;
    *out_len = 0;
    int wlen = MultiByteToWideChar(CP_UTF8, 0, url_utf8, -1, NULL, 0);
    if (wlen <= 1 || wlen > 4096) {
        snprintf(err_buf, err_sz, "invalid URL");
        return FALSE;
    }
    wchar_t wurl[4096];
    MultiByteToWideChar(CP_UTF8, 0, url_utf8, -1, wurl, 4096);

    URL_COMPONENTS uc;
    ZeroMemory(&uc, sizeof(uc));
    uc.dwStructSize = sizeof(uc);
    wchar_t host[256] = {0}, path[2048] = {0};
    uc.lpszHostName = host; uc.dwHostNameLength = 256;
    uc.lpszUrlPath = path; uc.dwUrlPathLength = 2048;
    if (!WinHttpCrackUrl(wurl, 0, 0, &uc)) {
        snprintf(err_buf, err_sz, "cannot parse URL");
        return FALSE;
    }
    if (uc.nScheme != INTERNET_SCHEME_HTTP && uc.nScheme != INTERNET_SCHEME_HTTPS) {
        snprintf(err_buf, err_sz, "only http/https supported");
        return FALSE;
    }

    HINTERNET hSession = WinHttpOpen(L"clash.meta", WINHTTP_ACCESS_TYPE_DEFAULT_PROXY,
                                     WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    if (!hSession) { snprintf(err_buf, err_sz, "WinHttpOpen failed"); return FALSE; }
    WinHttpSetTimeouts(hSession, 15000, 15000, 15000, 15000);
    DWORD redir = WINHTTP_OPTION_REDIRECT_POLICY_ALWAYS;
    WinHttpSetOption(hSession, WINHTTP_OPTION_REDIRECT_POLICY, &redir, sizeof(redir));

    HINTERNET hConnect = WinHttpConnect(hSession, host, uc.nPort, 0);
    if (!hConnect) {
        WinHttpCloseHandle(hSession);
        snprintf(err_buf, err_sz, "connect failed");
        return FALSE;
    }
    DWORD flags = (uc.nScheme == INTERNET_SCHEME_HTTPS) ? WINHTTP_FLAG_SECURE : 0;
    HINTERNET hReq = WinHttpOpenRequest(hConnect, L"GET", path[0] ? path : L"/",
                                        NULL, WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, flags);
    if (!hReq) {
        WinHttpCloseHandle(hConnect); WinHttpCloseHandle(hSession);
        snprintf(err_buf, err_sz, "open request failed");
        return FALSE;
    }
    WinHttpAddRequestHeaders(hReq, L"User-Agent: clash.meta\r\n", (ULONG)-1L,
                             WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE);
    if (!WinHttpSendRequest(hReq, WINHTTP_NO_ADDITIONAL_HEADERS, 0, WINHTTP_NO_REQUEST_DATA, 0, 0, 0) ||
        !WinHttpReceiveResponse(hReq, NULL)) {
        DWORD ec = GetLastError();
        WinHttpCloseHandle(hReq); WinHttpCloseHandle(hConnect); WinHttpCloseHandle(hSession);
        snprintf(err_buf, err_sz, "request failed (err=%lu)", ec);
        return FALSE;
    }

    DWORD status = 0, ssz = sizeof(status);
    WinHttpQueryHeaders(hReq, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                        WINHTTP_HEADER_NAME_BY_INDEX, &status, &ssz, WINHTTP_NO_HEADER_INDEX);
    if (status < 200 || status >= 300) {
        WinHttpCloseHandle(hReq); WinHttpCloseHandle(hConnect); WinHttpCloseHandle(hSession);
        snprintf(err_buf, err_sz, "HTTP status %lu", status);
        return FALSE;
    }

    const size_t MAX_SUB = 16 * 1024 * 1024;
    size_t cap = 65536, total = 0;
    char *buf = (char *)malloc(cap);
    if (!buf) {
        WinHttpCloseHandle(hReq); WinHttpCloseHandle(hConnect); WinHttpCloseHandle(hSession);
        snprintf(err_buf, err_sz, "out of memory");
        return FALSE;
    }
    DWORD avail = 0;
    while (WinHttpQueryDataAvailable(hReq, &avail) && avail > 0) {
        if (total + avail + 1 > MAX_SUB) {
            free(buf);
            WinHttpCloseHandle(hReq); WinHttpCloseHandle(hConnect); WinHttpCloseHandle(hSession);
            snprintf(err_buf, err_sz, "subscription exceeds 16MB limit");
            return FALSE;
        }
        if (total + avail + 1 > cap) {
            while (cap < total + avail + 1) cap *= 2;
            char *nb = (char *)realloc(buf, cap);
            if (!nb) {
                free(buf);
                WinHttpCloseHandle(hReq); WinHttpCloseHandle(hConnect); WinHttpCloseHandle(hSession);
                snprintf(err_buf, err_sz, "out of memory");
                return FALSE;
            }
            buf = nb;
        }
        DWORD read_n = 0;
        if (!WinHttpReadData(hReq, buf + total, avail, &read_n) || read_n == 0) break;
        total += read_n;
    }
    buf[total] = '\0';
    WinHttpCloseHandle(hReq); WinHttpCloseHandle(hConnect); WinHttpCloseHandle(hSession);

    if (total == 0) {
        free(buf);
        snprintf(err_buf, err_sz, "empty response");
        return FALSE;
    }
    if (is_html_payload(buf, total)) {
        free(buf);
        snprintf(err_buf, err_sz, "response looks like HTML error page");
        return FALSE;
    }
    *out_body = buf;
    *out_len = total;
    return TRUE;
}

static void parse_yaml_ports(const char *yaml, int *out_mixed, char *out_chost, size_t chost_sz, int *out_cport, BOOL *has_ctrl) {
    int mixed = 0, port = 0, cport = 19090;
    char chost[64] = "127.0.0.1";
    BOOL found_ctrl = FALSE;

    const char *p = yaml;
    if ((unsigned char)p[0] == 0xEF && (unsigned char)p[1] == 0xBB && (unsigned char)p[2] == 0xBF)
        p += 3;

    char line[512];
    while (*p) {
        size_t i = 0;
        while (*p && *p != '\n' && i < sizeof(line) - 1) line[i++] = *p++;
        if (*p == '\n') p++;
        line[i] = '\0';
        trim_ws(line);
        if (line[0] == '\0' || line[0] == '#') continue;

        if (strncmp(line, "mixed-port:", 11) == 0) {
            int v = atoi(line + 11);
            if (v > 0 && v <= 65535) mixed = v;
        } else if (strncmp(line, "port:", 5) == 0) {
            int v = atoi(line + 5);
            if (v > 0 && v <= 65535) port = v;
        } else if (strncmp(line, "external-controller:", 20) == 0) {
            char val[128];
            strncpy(val, line + 20, sizeof(val) - 1);
            val[sizeof(val) - 1] = '\0';
            trim_ws(val);
            /* strip quotes */
            size_t vl = strlen(val);
            if (vl >= 2 && (val[0] == '"' || val[0] == '\'') && val[vl - 1] == val[0]) {
                val[vl - 1] = '\0';
                memmove(val, val + 1, vl);
            }
            char *colon = strrchr(val, ':');
            if (colon) {
                int cv = atoi(colon + 1);
                if (cv > 0 && cv <= 65535) {
                    found_ctrl = TRUE;
                    cport = cv;
                    *colon = '\0';
                    trim_ws(val);
                    if (val[0] && strcmp(val, "0.0.0.0") != 0) {
                        strncpy(chost, val, sizeof(chost) - 1);
                        chost[sizeof(chost) - 1] = '\0';
                    }
                }
            }
        }
    }
    if (out_mixed) *out_mixed = mixed > 0 ? mixed : (port > 0 ? port : 17890);
    if (out_chost && chost_sz > 0) strncpy(out_chost, chost, chost_sz - 1);
    if (out_cport) *out_cport = cport;
    if (has_ctrl) *has_ctrl = found_ctrl;
}

static char *ensure_controller_in_yaml(const char *raw, size_t raw_len, size_t *out_len) {
    /* strip BOM first */
    if (raw_len >= 3 && (unsigned char)raw[0] == 0xEF &&
        (unsigned char)raw[1] == 0xBB && (unsigned char)raw[2] == 0xBF) {
        raw += 3;
        raw_len -= 3;
    }
    char *tmp = (char *)malloc(raw_len + 1);
    if (!tmp) return NULL;
    memcpy(tmp, raw, raw_len);
    tmp[raw_len] = '\0';

    BOOL has_ctrl = FALSE;
    parse_yaml_ports(tmp, &g_mixed_port, g_ctrl_host, sizeof(g_ctrl_host), &g_ctrl_port, &has_ctrl);
    if (has_ctrl) {
        *out_len = raw_len;
        return tmp;
    }
    const char *inject = "\nexternal-controller: 127.0.0.1:19090\n";
    size_t inj_len = strlen(inject);
    char *out = (char *)malloc(raw_len + inj_len + 1);
    if (!out) { free(tmp); return NULL; }
    memcpy(out, raw, raw_len);
    memcpy(out + raw_len, inject, inj_len);
    out[raw_len + inj_len] = '\0';
    free(tmp);
    parse_yaml_ports(out, &g_mixed_port, g_ctrl_host, sizeof(g_ctrl_host), &g_ctrl_port, &has_ctrl);
    *out_len = raw_len + inj_len;
    return out;
}

/* ---------- WinINET System Proxy ---------- */

static BOOL set_wininet_proxy(BOOL enable, int port) {
    if (g_headless) return TRUE; /* Never touch host WinINET in headless test */
    EnterCriticalSection(&g_lock);
    HKEY hKey = NULL;
    BOOL ok = FALSE;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, REG_INET_SETTINGS, 0, KEY_SET_VALUE, &hKey) != ERROR_SUCCESS) {
        LeaveCriticalSection(&g_lock);
        return FALSE;
    }
    DWORD en = enable ? 1 : 0;
    ok = (RegSetValueExW(hKey, L"ProxyEnable", 0, REG_DWORD, (const BYTE *)&en, sizeof(en)) == ERROR_SUCCESS);
    if (enable && ok) {
        wchar_t srv[64];
        swprintf(srv, 64, L"127.0.0.1:%d", port);
        srv[63] = L'\0';
        ok = (RegSetValueExW(hKey, L"ProxyServer", 0, REG_SZ, (const BYTE *)srv, (DWORD)((wcslen(srv) + 1) * sizeof(wchar_t))) == ERROR_SUCCESS);
        if (ok) {
            ok = (RegSetValueExW(hKey, L"ProxyOverride", 0, REG_SZ, (const BYTE *)PROXY_OVERRIDE, (DWORD)((wcslen(PROXY_OVERRIDE) + 1) * sizeof(wchar_t))) == ERROR_SUCCESS);
        }
    }
    RegCloseKey(hKey);
    InternetSetOptionW(NULL, INTERNET_OPTION_SETTINGS_CHANGED, NULL, 0);
    InternetSetOptionW(NULL, INTERNET_OPTION_REFRESH, NULL, 0);
    if (ok) g_sysproxy_on = enable;
    LeaveCriticalSection(&g_lock);
    return ok;
}

/* Idempotent, lock-free and heap-free restore: safe from Ctrl handler / SEH / atexit.
 * Only disables ProxyEnable when ProxyServer is still a 127.0.0.1 loopback endpoint,
 * so a user proxy changed mid-session is never clobbered. */
static void emergency_proxy_restore(void) {
    if (InterlockedCompareExchange(&g_proxy_restore_done, 1, 0) != 0) return;
    if (g_headless) return;
    HKEY hKey = NULL;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, REG_INET_SETTINGS, 0, KEY_QUERY_VALUE | KEY_SET_VALUE, &hKey) != ERROR_SUCCESS)
        return;
    DWORD en = 0, en_sz = sizeof(en), type = 0;
    wchar_t srv[128] = {0};
    DWORD srv_sz = sizeof(srv);
    BOOL touched = FALSE;
    if (RegQueryValueExW(hKey, L"ProxyEnable", NULL, &type, (BYTE *)&en, &en_sz) == ERROR_SUCCESS &&
        type == REG_DWORD && en == 1 &&
        RegQueryValueExW(hKey, L"ProxyServer", NULL, &type, (BYTE *)srv, &srv_sz) == ERROR_SUCCESS &&
        type == REG_SZ && srv_sz >= sizeof(wchar_t) && srv_sz <= sizeof(srv)) {
        srv[(srv_sz / sizeof(wchar_t)) - 1] = L'\0';
        if (proxy_policy_is_loopback_proxy_server(srv)) {
            DWORD zero = 0;
            touched = (RegSetValueExW(hKey, L"ProxyEnable", 0, REG_DWORD, (const BYTE *)&zero, sizeof(zero)) == ERROR_SUCCESS);
        }
    }
    RegCloseKey(hKey);
    if (touched) {
        InternetSetOptionW(NULL, INTERNET_OPTION_SETTINGS_CHANGED, NULL, 0);
        InternetSetOptionW(NULL, INTERNET_OPTION_REFRESH, NULL, 0);
    }
    g_sysproxy_on = FALSE;
}

static BOOL WINAPI console_ctrl_handler(DWORD ctrl_type) {
    if (!proxy_policy_ctrl_is_shutdown_event((unsigned long)ctrl_type)) return FALSE;
    InterlockedExchange(&g_running, 0);
    emergency_proxy_restore();
    HWND h = g_hwnd;
    if (h) PostMessageW(h, WM_CLOSE, 0, 0);
    return TRUE;
}

static void atexit_proxy_restore(void) {
    emergency_proxy_restore();
}

static LONG WINAPI unhandled_exception_filter(EXCEPTION_POINTERS *info) {
    (void)info;
    emergency_proxy_restore();
    return EXCEPTION_CONTINUE_SEARCH;
}

static void cleanup_stale_proxy_on_boot(void) {
    if (g_headless) return;
    HKEY hKey = NULL;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, REG_INET_SETTINGS, 0, KEY_QUERY_VALUE, &hKey) != ERROR_SUCCESS)
        return;
    DWORD en = 0, en_sz = sizeof(en), en_type = 0;
    wchar_t srv[128] = {0};
    DWORD srv_sz = sizeof(srv), srv_type = 0;
    BOOL valid = (RegQueryValueExW(hKey, L"ProxyEnable", NULL, &en_type, (BYTE *)&en, &en_sz) == ERROR_SUCCESS &&
        en_type == REG_DWORD && en_sz == sizeof(en) &&
        RegQueryValueExW(hKey, L"ProxyServer", NULL, &srv_type, (BYTE *)srv, &srv_sz) == ERROR_SUCCESS &&
        srv_type == REG_SZ && srv_sz >= sizeof(wchar_t) && srv_sz <= sizeof(srv));
    RegCloseKey(hKey);
    if (valid) {
        srv[(srv_sz / sizeof(wchar_t)) - 1] = L'\0';
        if (en == 1 && proxy_policy_is_loopback_proxy_server(srv)) {
            set_wininet_proxy(FALSE, 0);
        }
    }
}

/* ---------- Core Process (Job Object) ---------- */

static void stop_core_locked(void) {
    if (g_core_running) {
        TerminateProcess(g_core_pi.hProcess, 0);
        WaitForSingleObject(g_core_pi.hProcess, 2000);
        CloseHandle(g_core_pi.hThread);
        CloseHandle(g_core_pi.hProcess);
        ZeroMemory(&g_core_pi, sizeof(g_core_pi));
        g_core_running = FALSE;
    }
}

static BOOL start_core_locked(void) {
    stop_core_locked();
    if (!g_job) {
        g_job = CreateJobObjectW(NULL, NULL);
        if (g_job) {
            JOBOBJECT_EXTENDED_LIMIT_INFORMATION jeli;
            ZeroMemory(&jeli, sizeof(jeli));
            jeli.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            SetInformationJobObject(g_job, JobObjectExtendedLimitInformation, &jeli, sizeof(jeli));
        }
    }
    wchar_t cmd[MAX_PATH * 3];
    swprintf(cmd, sizeof(cmd) / sizeof(cmd[0]), L"\"%s\" --standalone \"%s\"", g_core_exe, g_cfg_path);
    STARTUPINFOW si;
    ZeroMemory(&si, sizeof(si));
    si.cb = sizeof(si);
    ZeroMemory(&g_core_pi, sizeof(g_core_pi));
    BOOL ok = CreateProcessW(
        g_core_exe, cmd, NULL, NULL, FALSE,
        CREATE_NO_WINDOW | CREATE_SUSPENDED,
        NULL, g_exe_dir, &si, &g_core_pi);
    if (!ok) return FALSE;
    if (g_job) AssignProcessToJobObject(g_job, g_core_pi.hProcess);
    ResumeThread(g_core_pi.hThread);
    g_core_running = TRUE;
    return TRUE;
}

/* ---------- HTTP Server Helpers ---------- */

static void send_all(SOCKET s, const char *buf, int len) {
    int sent = 0;
    while (sent < len) {
        int n = send(s, buf + sent, len - sent, 0);
        if (n <= 0) break;
        sent += n;
    }
}

static void send_http(SOCKET s, int code, const char *status, const char *ctype, const void *body, size_t body_len) {
    char hdr[512];
    int hlen = snprintf(hdr, sizeof(hdr),
        "HTTP/1.1 %d %s\r\n"
        "Content-Type: %s\r\n"
        "Content-Length: %zu\r\n"
        "Connection: close\r\n"
        "Cache-Control: no-store\r\n\r\n",
        code, status, ctype, body_len);
    send_all(s, hdr, hlen);
    if (body && body_len > 0) send_all(s, (const char *)body, (int)body_len);
}

static void proxy_to_core(SOCKET client, const char *method, const char *subpath, const char *req_body, size_t body_len, const char *ctype) {
    char host[64]; int port;
    EnterCriticalSection(&g_lock);
    strncpy(host, g_ctrl_host, sizeof(host) - 1);
    host[sizeof(host) - 1] = '\0';
    port = g_ctrl_port;
    LeaveCriticalSection(&g_lock);

    SOCKET up = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (up == INVALID_SOCKET) {
        send_http(client, 502, "Bad Gateway", "application/json", "{\"error\":\"socket\"}", 18);
        return;
    }
    DWORD tv = 4000;
    int nd = 1;
    setsockopt(up, IPPROTO_TCP, TCP_NODELAY, (const char *)&nd, sizeof(nd));
    setsockopt(up, SOL_SOCKET, SO_RCVTIMEO, (const char *)&tv, sizeof(tv));
    setsockopt(up, SOL_SOCKET, SO_SNDTIMEO, (const char *)&tv, sizeof(tv));
    struct sockaddr_in addr;
    ZeroMemory(&addr, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((u_short)port);
    addr.sin_addr.s_addr = inet_addr(host);
    if (connect(up, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        closesocket(up);
        send_http(client, 502, "Bad Gateway", "application/json", "{\"error\":\"core unreachable\"}", 28);
        return;
    }
    char hdr[1024];
    int hlen = snprintf(hdr, sizeof(hdr),
        "%s %s HTTP/1.1\r\n"
        "Host: %s:%d\r\n"
        "Content-Type: %s\r\n"
        "Content-Length: %zu\r\n"
        "Connection: close\r\n\r\n",
        method, subpath, host, port,
        ctype && ctype[0] ? ctype : "application/json",
        body_len);
    send_all(up, hdr, hlen);
    if (req_body && body_len > 0) send_all(up, req_body, (int)body_len);

    char buf[65536];
    int n;
    while ((n = recv(up, buf, sizeof(buf), 0)) > 0) {
        send_all(client, buf, n);
    }
    closesocket(up);
}

static void handle_client(SOCKET client) {
    DWORD tv = 4000;
    int nd = 1;
    setsockopt(client, IPPROTO_TCP, TCP_NODELAY, (const char *)&nd, sizeof(nd));
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, (const char *)&tv, sizeof(tv));
    size_t cap = 65536, len = 0;
    char *req = (char *)malloc(cap);
    if (!req) { closesocket(client); return; }

    char *hdr_end = NULL;
    size_t content_len = 0;
    while (len < 2 * 1024 * 1024) {
        if (len + 4096 >= cap) {
            cap *= 2;
            char *nq = (char *)realloc(req, cap);
            if (!nq) break;
            req = nq;
        }
        int n = recv(client, req + len, (int)(cap - len - 1), 0);
        if (n <= 0) break;
        len += (size_t)n;
        req[len] = '\0';
        if (!hdr_end) {
            hdr_end = strstr(req, "\r\n\r\n");
            if (hdr_end) {
                char *cl = strstr(req, "Content-Length:");
                if (!cl) cl = strstr(req, "content-length:");
                if (cl && cl < hdr_end) content_len = (size_t)strtoul(cl + 15, NULL, 10);
            }
        }
        if (hdr_end) {
            size_t body_got = len - (size_t)((hdr_end + 4) - req);
            if (body_got >= content_len) break;
        }
    }
    if (!hdr_end) { free(req); closesocket(client); return; }

    char method[16] = {0}, path[1024] = {0};
    sscanf(req, "%15s %1023s", method, path);
    char ctype[128] = "application/json";
    char *ct = strstr(req, "Content-Type:");
    if (!ct) ct = strstr(req, "content-type:");
    if (ct && ct < hdr_end) {
        ct += 13;
        while (*ct == ' ') ct++;
        size_t i = 0;
        while (ct[i] && ct[i] != '\r' && ct[i] != '\n' && i < sizeof(ctype) - 1) {
            ctype[i] = ct[i]; i++;
        }
        ctype[i] = '\0';
    }
    char *body = hdr_end + 4;
    size_t body_len = len - (size_t)(body - req);

    if (strcmp(method, "GET") == 0 && (strcmp(path, "/") == 0 || strcmp(path, "/index.html") == 0)) {
        send_http(client, 200, "OK", "text/html; charset=utf-8", CLASHIC_UI_HTML, CLASHIC_UI_HTML_LEN);
    } else if (strcmp(path, "/api/config") == 0 && strcmp(method, "GET") == 0) {
        size_t flen = 0;
        EnterCriticalSection(&g_lock);
        char *cfg = read_file_all(g_cfg_path, &flen);
        LeaveCriticalSection(&g_lock);
        if (cfg) {
            send_http(client, 200, "OK", "text/plain; charset=utf-8", cfg, flen);
            free(cfg);
        } else {
            send_http(client, 404, "Not Found", "text/plain", "missing config", 14);
        }
    } else if (strcmp(path, "/api/config") == 0 && strcmp(method, "POST") == 0) {
        size_t clean_len = 0;
        EnterCriticalSection(&g_lock);
        char *clean = ensure_controller_in_yaml(body, body_len, &clean_len);
        BOOL wok = FALSE, sok = FALSE;
        if (clean) {
            wok = write_file_atomic_nobom(g_cfg_path, clean, clean_len);
            if (wok) sok = start_core_locked();
            free(clean);
        }
        LeaveCriticalSection(&g_lock);
        if (wok && sok) {
            send_http(client, 200, "OK", "application/json", "{\"ok\":true}", 11);
        } else {
            send_http(client, 500, "Internal Server Error", "application/json", "{\"ok\":false}", 12);
        }
    } else if (strcmp(path, "/api/subscribe") == 0 && strcmp(method, "GET") == 0) {
        size_t slen = 0;
        EnterCriticalSection(&g_lock);
        char *sub = read_file_all(g_sub_path, &slen);
        LeaveCriticalSection(&g_lock);
        char esc[2048] = {0}, json[2176];
        if (sub) { trim_ws(sub); json_escape(sub, esc, sizeof(esc)); free(sub); }
        int jn = snprintf(json, sizeof(json), "{\"url\":\"%s\"}", esc);
        send_http(client, 200, "OK", "application/json", json, (size_t)jn);
    } else if (strcmp(path, "/api/subscribe") == 0 && strcmp(method, "POST") == 0) {
        char url[2048] = {0}, err[256] = {0}, esc[320] = {0}, json[512];
        if (!extract_url_from_body(body, url, sizeof(url))) {
            send_http(client, 400, "Bad Request", "application/json",
                      "{\"ok\":false,\"error\":\"invalid http/https url\"}", 45);
        } else {
            char *sub_body = NULL;
            size_t sub_len = 0;
            if (!winhttp_fetch_sub(url, &sub_body, &sub_len, err, sizeof(err))) {
                json_escape(err, esc, sizeof(esc));
                int jn = snprintf(json, sizeof(json), "{\"ok\":false,\"error\":\"%s\"}", esc);
                send_http(client, 200, "OK", "application/json", json, (size_t)jn);
            } else {
                size_t clean_len = 0;
                int port = 0;
                EnterCriticalSection(&g_lock);
                char *clean = ensure_controller_in_yaml(sub_body, sub_len, &clean_len);
                BOOL wok = FALSE, sok = FALSE;
                if (clean) {
                    wok = write_file_atomic_nobom(g_cfg_path, clean, clean_len);
                    if (wok) {
                        write_file_atomic_nobom(g_sub_path, url, strlen(url));
                        sok = start_core_locked();
                    }
                    port = g_mixed_port;
                    free(clean);
                }
                LeaveCriticalSection(&g_lock);
                free(sub_body);
                if (wok && sok) {
                    int jn = snprintf(json, sizeof(json),
                        "{\"ok\":true,\"bytes\":%zu,\"port\":%d}", clean_len, port);
                    send_http(client, 200, "OK", "application/json", json, (size_t)jn);
                } else {
                    send_http(client, 500, "Internal Server Error", "application/json",
                        "{\"ok\":false,\"error\":\"save or reload failed\"}", 46);
                }
            }
        }
    } else if (strcmp(path, "/api/sysproxy") == 0 && strcmp(method, "GET") == 0) {
        char json[256];
        EnterCriticalSection(&g_lock);
        int jn = snprintf(json, sizeof(json),
            "{\"enabled\":%s,\"port\":%d,\"controller\":\"%s:%d\",\"headless\":%s}",
            g_sysproxy_on ? "true" : "false", g_mixed_port, g_ctrl_host, g_ctrl_port,
            g_headless ? "true" : "false");
        LeaveCriticalSection(&g_lock);
        send_http(client, 200, "OK", "application/json", json, (size_t)jn);
    } else if (strcmp(path, "/api/sysproxy") == 0 && strcmp(method, "POST") == 0) {
        BOOL want = (strstr(body, "true") != NULL);
        EnterCriticalSection(&g_lock);
        int port = g_mixed_port;
        BOOL ok = set_wininet_proxy(want, port);
        BOOL cur = g_sysproxy_on;
        LeaveCriticalSection(&g_lock);
        char json[128];
        int jn = snprintf(json, sizeof(json), "{\"ok\":%s,\"enabled\":%s}", ok ? "true" : "false", cur ? "true" : "false");
        send_http(client, ok ? 200 : 500, ok ? "OK" : "Internal Server Error", "application/json", json, (size_t)jn);
    } else if (strncmp(path, "/api/core/", 10) == 0) {
        proxy_to_core(client, method, path + 9, body, body_len, ctype);
    } else {
        send_http(client, 404, "Not Found", "application/json", "{\"error\":\"not found\"}", 21);
    }
    free(req);
    closesocket(client);
}

static DWORD WINAPI client_worker_thread(LPVOID arg) {
    SOCKET c = (SOCKET)(uintptr_t)arg;
    handle_client(c);
    return 0;
}

static DWORD WINAPI http_server_thread(LPVOID arg) {
    (void)arg;
    while (g_running) {
        SOCKET c = accept(g_listen_sock, NULL, NULL);
        if (c == INVALID_SOCKET) {
            if (!g_running) break;
            Sleep(20);
            continue;
        }
        HANDLE ht = CreateThread(NULL, 0, client_worker_thread, (LPVOID)(uintptr_t)c, 0, NULL);
        if (ht) {
            CloseHandle(ht);
        } else {
            handle_client(c);
        }
    }
    return 0;
}

static BOOL start_http_server(void) {
    g_listen_sock = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (g_listen_sock == INVALID_SOCKET) return FALSE;
    struct sockaddr_in addr;
    ZeroMemory(&addr, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = inet_addr("127.0.0.1");
    addr.sin_port = htons(0);
    if (bind(g_listen_sock, (struct sockaddr *)&addr, sizeof(addr)) != 0) return FALSE;
    if (listen(g_listen_sock, 16) != 0) return FALSE;
    int alen = sizeof(addr);
    getsockname(g_listen_sock, (struct sockaddr *)&addr, &alen);
    g_ui_port = ntohs(addr.sin_port);
    CreateThread(NULL, 0, http_server_thread, NULL, 0, NULL);
    return TRUE;
}

/* ---------- Panel Window (on-demand Edge App Mode) ---------- */

static void open_panel(void) {
    wchar_t url[128], args[256];
    swprintf(url, 128, L"http://127.0.0.1:%d/", g_ui_port);
    swprintf(args, 256, L"--app=%s --window-size=440,780", url);
    HINSTANCE r = ShellExecuteW(NULL, L"open", L"msedge.exe", args, NULL, SW_SHOWNORMAL);
    if ((INT_PTR)r <= 32) {
        ShellExecuteW(NULL, L"open", url, NULL, NULL, SW_SHOWNORMAL);
    }
}

static LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    switch (msg) {
        case WM_TRAYICON:
            if (lp == WM_LBUTTONDBLCLK) {
                open_panel();
            } else if (lp == WM_RBUTTONUP) {
                POINT pt;
                GetCursorPos(&pt);
                HMENU menu = CreatePopupMenu();
                AppendMenuW(menu, MF_STRING, ID_TRAY_OPEN, L"打开控制面板");
                AppendMenuW(menu, MF_STRING | (g_sysproxy_on ? MF_CHECKED : 0), ID_TRAY_PROXY, L"系统代理");
                AppendMenuW(menu, MF_STRING, ID_TRAY_RELOAD, L"重载配置");
                AppendMenuW(menu, MF_STRING, ID_TRAY_DATADIR, L"打开配置目录");
                AppendMenuW(menu, MF_SEPARATOR, 0, NULL);
                AppendMenuW(menu, MF_STRING, ID_TRAY_EXIT, L"退出");
                SetForegroundWindow(hwnd);
                TrackPopupMenu(menu, TPM_RIGHTBUTTON, pt.x, pt.y, 0, hwnd, NULL);
                DestroyMenu(menu);
            }
            return 0;
        case WM_COMMAND:
            switch (LOWORD(wp)) {
                case ID_TRAY_OPEN: open_panel(); break;
                case ID_TRAY_PROXY:
                    set_wininet_proxy(!g_sysproxy_on, g_mixed_port);
                    break;
                case ID_TRAY_RELOAD:
                    EnterCriticalSection(&g_lock);
                    start_core_locked();
                    LeaveCriticalSection(&g_lock);
                    break;
                case ID_TRAY_DATADIR:
                    ShellExecuteW(NULL, L"open", g_data_dir, NULL, NULL, SW_SHOWNORMAL);
                    break;
                case ID_TRAY_EXIT:
                    DestroyWindow(hwnd);
                    break;
            }
            return 0;
        case WM_CLOSE:
            DestroyWindow(hwnd);
            return 0;
        case WM_ENDSESSION:
            if (wp == TRUE) {
                InterlockedExchange(&g_running, 0);
                emergency_proxy_restore();
                EnterCriticalSection(&g_lock);
                stop_core_locked();
                LeaveCriticalSection(&g_lock);
                PostQuitMessage(0);
            }
            return 0;
        case WM_DESTROY:
            InterlockedExchange(&g_running, 0);
            Shell_NotifyIconW(NIM_DELETE, &g_nid);
            emergency_proxy_restore();
            PostQuitMessage(0);
            return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

int WINAPI WinMain(HINSTANCE hInst, HINSTANCE hPrev, LPSTR lpCmd, int nShow) {
    (void)hPrev; (void)nShow;
    if (lpCmd && strstr(lpCmd, "--headless-test")) g_headless = TRUE;

    InitializeCriticalSection(&g_lock);
    SetUnhandledExceptionFilter(unhandled_exception_filter);
    SetConsoleCtrlHandler(console_ctrl_handler, TRUE);
    atexit(atexit_proxy_restore);
    WSADATA wsa;
    WSAStartup(MAKEWORD(2, 2), &wsa);

    GetModuleFileNameW(NULL, g_exe_dir, MAX_PATH);
    wchar_t *slash = wcsrchr(g_exe_dir, L'\\');
    if (slash) *slash = L'\0';
    swprintf(g_data_dir, MAX_PATH, L"%s\\data", g_exe_dir);
    swprintf(g_cfg_path, MAX_PATH, L"%s\\config.yaml", g_data_dir);
    swprintf(g_sub_path, MAX_PATH, L"%s\\sub_url.txt", g_data_dir);
    swprintf(g_core_exe, MAX_PATH, L"%s\\clashic-core.exe", g_exe_dir);
    CreateDirectoryW(g_data_dir, NULL);

    /* Export Windows ROOT CA bundle and inject SSL_CERT_FILE (unless already set). */
    ensure_windows_ca_bundle(g_data_dir);

    /* Ensure default config exists */
    if (GetFileAttributesW(g_cfg_path) == INVALID_FILE_ATTRIBUTES) {
        write_file_nobom(g_cfg_path, DEFAULT_YAML, strlen(DEFAULT_YAML));
    }
    size_t flen = 0;
    char *cur = read_file_all(g_cfg_path, &flen);
    if (cur) {
        BOOL hc = FALSE;
        parse_yaml_ports(cur, &g_mixed_port, g_ctrl_host, sizeof(g_ctrl_host), &g_ctrl_port, &hc);
        free(cur);
    }

    cleanup_stale_proxy_on_boot();
    EnterCriticalSection(&g_lock);
    start_core_locked();
    LeaveCriticalSection(&g_lock);

    if (!start_http_server()) {
        emergency_proxy_restore();
        EnterCriticalSection(&g_lock);
        stop_core_locked();
        LeaveCriticalSection(&g_lock);
        SetConsoleCtrlHandler(console_ctrl_handler, FALSE);
        SetUnhandledExceptionFilter(NULL);
        WSACleanup();
        DeleteCriticalSection(&g_lock);
        return 1;
    }

    /* Record UI port for headless automation without requiring console popup */
    wchar_t port_path[MAX_PATH];
    swprintf(port_path, MAX_PATH, L"%s\\ui.port", g_data_dir);
    char pbuf[32];
    int plen = snprintf(pbuf, sizeof(pbuf), "%d\n", g_ui_port);
    write_file_nobom(port_path, pbuf, (size_t)plen);

    if (g_headless) {
        while (g_running) {
            Sleep(200);
        }
    } else {
        WNDCLASSW wc;
        ZeroMemory(&wc, sizeof(wc));
        wc.lpfnWndProc = WndProc;
        wc.hInstance = hInst;
        wc.lpszClassName = L"CLASHIC_TRAY_WND";
        RegisterClassW(&wc);
        g_hwnd = CreateWindowExW(0, wc.lpszClassName, L"CLASHIC", 0, 0, 0, 0, 0, HWND_MESSAGE, NULL, hInst, NULL);
        ZeroMemory(&g_nid, sizeof(g_nid));
        g_nid.cbSize = sizeof(g_nid);
        g_nid.hWnd = g_hwnd;
        g_nid.uID = 1;
        g_nid.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
        g_nid.uCallbackMessage = WM_TRAYICON;
        g_nid.hIcon = LoadIconW(NULL, MAKEINTRESOURCEW(32512));
        wcscpy(g_nid.szTip, L"CLASHIC");
        Shell_NotifyIconW(NIM_ADD, &g_nid);

        MSG msg;
        while (GetMessageW(&msg, NULL, 0, 0) > 0) {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }

    InterlockedExchange(&g_running, 0);
    if (g_listen_sock != INVALID_SOCKET) closesocket(g_listen_sock);
    emergency_proxy_restore();
    EnterCriticalSection(&g_lock);
    stop_core_locked();
    LeaveCriticalSection(&g_lock);
    if (g_job) CloseHandle(g_job);
    SetConsoleCtrlHandler(console_ctrl_handler, FALSE);
    SetUnhandledExceptionFilter(NULL);
    WSACleanup();
    DeleteCriticalSection(&g_lock);
    return 0;
}
