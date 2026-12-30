package mutsumi_core.component.tls

import std.unittest.*
import std.unittest.testmacro.*
import mutsumi_core.component.ca

@Test
public class TlsCaPoolHardeningTests {
    @TestCase
    public func testLoadCaPemDuplicateCrlfCommentsAndCleanErrorQueue() {
        let certPem = tlsTestCertPem()
        let certCrlf = certPem.replace("\n", "\r\n")
        let bundle = "# leading comment\r\n" + certCrlf + "# duplicate cert below\r\n" + certCrlf

        let ctx = unsafe { SSL_CTX_new(TLS_client_method()) }
        @Assert(!ctx.isNull(), true)
        try {
            // Load bundle containing duplicate cert + CRLF + comments
            let err1 = loadCaPem(ctx, bundle)
            @Assert(err1.isNone(), true)
            @Assert(unsafe { ERR_peek_last_error() } == 0, true)

            // Re-loading the exact same cert must tolerate X509_R_CERT_ALREADY_IN_HASH_TABLE
            let err2 = loadCaPem(ctx, certPem)
            @Assert(err2.isNone(), true)
            @Assert(unsafe { ERR_peek_last_error() } == 0, true)

            // Invalid PEM returns error and still clears OpenSSL error queue
            let errBad = loadCaPem(ctx, "not valid pem content")
            @Assert(errBad.isSome(), true)
            @Assert(unsafe { ERR_peek_last_error() } == 0, true)
        } finally {
            unsafe { SSL_CTX_free(ctx) }
        }
    }

    @TestCase
    public func testEffectiveCaPemAndClientCtxKeyFollowGlobalPool() {
        ca.ResetCertificate()
        try {
            let cfg = TLSConfig()
            @Assert(effectiveCaPem(""), "")
            let keyBefore = buildClientCtxKey(cfg, false)

            let certPem = tlsTestCertPem()
            @Assert(ca.AddCertificatePem(certPem).isNone(), true)
            let eff = effectiveCaPem("")
            @Assert(eff.contains("-----BEGIN CERTIFICATE-----"), true)
            let keyAfter = buildClientCtxKey(cfg, false)
            @Assert(keyBefore != keyAfter, true)

            ca.ResetCertificate()
            let keyReset = buildClientCtxKey(cfg, false)
            @Assert(keyReset, keyBefore)
        } finally {
            ca.ResetCertificate()
        }
    }
}
