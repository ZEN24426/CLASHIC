package mutsumi_core.component.ca

import std.fs.{File, Path, OpenMode, remove}
import std.unittest.*
import std.unittest.testmacro.*

private let DUMMY_PEM: String = "-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n"

@Test
public class CaPoolTests {
    @TestCase
    public func testAddPemInlinePathAndReset() {
        ResetCertificate()
        try {
            @Assert(GetGlobalCaPem(), "")
            @Assert(AddCertificatePem("").isSome(), true)
            @Assert(AddCertificatePem("   \r\n  ").isSome(), true)
            @Assert(AddCertificatePem("not a pem certificate").isSome(), true)
            @Assert(AddCertificate("").isSome(), true)
            @Assert(AddCertificate("/nonexistent/clashic_ca_missing.pem").isSome(), true)

            // Inline PEM via AddCertificatePem
            @Assert(AddCertificatePem(DUMMY_PEM).isNone(), true)
            let p1 = GetGlobalCaPem()
            @Assert(p1.contains("-----BEGIN CERTIFICATE-----"), true)
            @Assert(p1.endsWith("\n"), true)

            // Inline PEM via AddCertificate (zero file I/O)
            let inlineNoNl = "-----BEGIN CERTIFICATE-----\nMIIC\n-----END CERTIFICATE-----"
            @Assert(AddCertificate(inlineNoNl).isNone(), true)
            let p2 = GetGlobalCaPem()
            @Assert(p2.contains("MIIC"), true)
            @Assert(p2.endsWith("\n"), true)

            // File path via AddCertificate
            let tmpPath = "/tmp/clashic_ca_pool_unit_test.pem"
            try {
                let f = File(Path(tmpPath), Write)
                f.write("-----BEGIN CERTIFICATE-----\nMIID\n-----END CERTIFICATE-----\n".toArray())
                f.close()
                @Assert(AddCertificate(tmpPath).isNone(), true)
                @Assert(GetGlobalCaPem().contains("MIID"), true)
            } finally {
                try { remove(Path(tmpPath)) } catch (_: Exception) {}
            }

            // Oversized PEM rejected
            let big = "-----BEGIN CERTIFICATE-----\n" + String.fromUtf8(Array<Byte>(MAX_GLOBAL_CA_PEM_BYTES + 1, repeat: 65)) + "\n-----END CERTIFICATE-----"
            @Assert(AddCertificatePem(big).isSome(), true)

            // Reset clears pool
            ResetCertificate()
            @Assert(GetGlobalCaPem(), "")
        } finally {
            ResetCertificate()
        }
    }
}
