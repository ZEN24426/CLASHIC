#ifndef CLASHIC_CA_EXPORT_H
#define CLASHIC_CA_EXPORT_H

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <wincrypt.h>
#include <stdio.h>
#include <stdlib.h>

/*
 * Exports Windows trusted root CA certificates (CurrentUser/LocalMachine "ROOT")
 * into a single LF-delimited PEM bundle file and sets SSL_CERT_FILE when unset.
 *
 * Uses atomic write (dest_path + ".tmp" -> MoveFileExW replace) and cleans up
 * temporary files and CryptoAPI handles on all paths. Read-only access to the
 * ROOT certificate store; no private keys are ever accessed.
 */
static int export_windows_root_ca_pem(const wchar_t *dest_path, size_t *out_cert_count) {
    if (out_cert_count) *out_cert_count = 0;
    if (!dest_path || !dest_path[0]) return -1;

    size_t dlen = wcslen(dest_path);
    if (dlen + 5 >= MAX_PATH * 2) return -1;

    wchar_t tmp_path[MAX_PATH * 2];
    _snwprintf(tmp_path, sizeof(tmp_path) / sizeof(tmp_path[0]), L"%s.tmp", dest_path);
    tmp_path[(sizeof(tmp_path) / sizeof(tmp_path[0])) - 1] = L'\0';

    HCERTSTORE store = CertOpenStore(
        CERT_STORE_PROV_SYSTEM_W,
        0,
        (HCRYPTPROV_LEGACY)0,
        CERT_SYSTEM_STORE_CURRENT_USER | CERT_STORE_READONLY_FLAG,
        L"ROOT");
    if (!store) {
        store = CertOpenSystemStoreW((HCRYPTPROV_LEGACY)0, L"ROOT");
    }
    if (!store) return -2;

    HANDLE hFile = CreateFileW(
        tmp_path,
        GENERIC_WRITE,
        0,
        NULL,
        CREATE_ALWAYS,
        FILE_ATTRIBUTE_NORMAL,
        NULL);
    if (hFile == INVALID_HANDLE_VALUE) {
        CertCloseStore(store, 0);
        return -3;
    }

    size_t count = 0;
    int write_err = 0;
    PCCERT_CONTEXT pCert = NULL;
    while ((pCert = CertEnumCertificatesInStore(store, pCert)) != NULL) {
        if ((pCert->dwCertEncodingType & X509_ASN_ENCODING) == 0) continue;
        if (!pCert->pbCertEncoded || pCert->cbCertEncoded == 0) continue;

        DWORD pem_len = 0;
        if (!CryptBinaryToStringA(
                pCert->pbCertEncoded,
                pCert->cbCertEncoded,
                CRYPT_STRING_BASE64HEADER | CRYPT_STRING_NOCR,
                NULL,
                &pem_len) || pem_len == 0) {
            continue;
        }

        char *pem = (char *)malloc((size_t)pem_len + 2);
        if (!pem) {
            write_err = -4;
            break;
        }

        DWORD actual_len = pem_len;
        if (!CryptBinaryToStringA(
                pCert->pbCertEncoded,
                pCert->cbCertEncoded,
                CRYPT_STRING_BASE64HEADER | CRYPT_STRING_NOCR,
                pem,
                &actual_len)) {
            free(pem);
            continue;
        }

        /* CryptBinaryToStringA returns length excluding NUL when writing into buffer */
        size_t nwrite = (size_t)actual_len;
        while (nwrite > 0 && pem[nwrite - 1] == '\0') nwrite--;
        if (nwrite > 0 && pem[nwrite - 1] != '\n') {
            pem[nwrite++] = '\n';
        }

        DWORD written = 0;
        if (!WriteFile(hFile, pem, (DWORD)nwrite, &written, NULL) || written != (DWORD)nwrite) {
            free(pem);
            write_err = -5;
            break;
        }
        free(pem);
        count++;
    }

    if (pCert) CertFreeCertificateContext(pCert);
    CertCloseStore(store, 0);
    if (!FlushFileBuffers(hFile)) {
        write_err = -6;
    }
    CloseHandle(hFile);

    if (write_err != 0 || count == 0) {
        DeleteFileW(tmp_path);
        return (write_err != 0) ? write_err : -7;
    }

    if (!MoveFileExW(tmp_path, dest_path, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        DeleteFileW(tmp_path);
        return -8;
    }

    if (out_cert_count) *out_cert_count = count;
    return 0;
}

static int ensure_windows_ca_bundle(const wchar_t *data_dir) {
    /* Respect explicit user/test override */
    DWORD existing = GetEnvironmentVariableW(L"SSL_CERT_FILE", NULL, 0);
    if (existing > 1) {
        return 0;
    }
    if (!data_dir || !data_dir[0]) return -1;

    wchar_t pem_path[MAX_PATH * 2];
    _snwprintf(pem_path, sizeof(pem_path) / sizeof(pem_path[0]), L"%s\\system-cacerts.pem", data_dir);
    pem_path[(sizeof(pem_path) / sizeof(pem_path[0])) - 1] = L'\0';

    size_t cert_count = 0;
    int rc = export_windows_root_ca_pem(pem_path, &cert_count);
    if (rc != 0 || cert_count == 0) {
        return (rc != 0) ? rc : -7;
    }
    if (!SetEnvironmentVariableW(L"SSL_CERT_FILE", pem_path)) {
        return -9;
    }
    return 0;
}

#endif /* CLASHIC_CA_EXPORT_H */
