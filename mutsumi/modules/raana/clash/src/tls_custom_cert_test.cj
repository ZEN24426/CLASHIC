package raana_clash

import std.unittest.*
import std.unittest.testmacro.*

@Test
public class TlsCustomCertParserTests {
    @TestCase
    public func testCustomCertificatesAndLegacyTypoAndInlinePem() {
        let yaml = """
mixed-port: 7890
tls:
  custom-certificates:
    - "/path/to/ca1.pem"
    - ""
    - |
      -----BEGIN CERTIFICATE-----
      MIIB
      -----END CERTIFICATE-----
  custom-certifactes:
    - "/path/to/legacy-ca.pem"
    - "   "
rules:
  - MATCH,DIRECT
"""
        let (irOpt, err) = parseClashIR(yaml.toArray())
        @Assert(err.isNone(), true)
        let ir = irOpt.getOrThrow()
        @Assert(ir.tls.CustomTrustCert.size, 3)
        @Assert(ir.tls.CustomTrustCert[0], "/path/to/ca1.pem")
        @Assert(ir.tls.CustomTrustCert[1].contains("-----BEGIN CERTIFICATE-----"), true)
        @Assert(ir.tls.CustomTrustCert[2], "/path/to/legacy-ca.pem")

        let (cfg, cerr) = UnmarshalClashConfig(yaml.toArray())
        @Assert(cerr.isNone(), true)
        @Assert(cfg.TLS.CustomTrustCert.size, 3)
        @Assert(cfg.TLS.CustomTrustCert[0], "/path/to/ca1.pem")
        @Assert(cfg.TLS.CustomTrustCert[2], "/path/to/legacy-ca.pem")
    }

    @TestCase
    public func testMissingOrEmptyTlsSectionLeavesCustomTrustCertEmpty() {
        let yamlMissing = """
mixed-port: 7890
rules:
  - MATCH,DIRECT
"""
        let (ir1, err1) = parseClashIR(yamlMissing.toArray())
        @Assert(err1.isNone(), true)
        @Assert(ir1.getOrThrow().tls.CustomTrustCert.size, 0)

        let yamlEmpty = """
mixed-port: 7890
tls:
  custom-certificates: []
rules:
  - MATCH,DIRECT
"""
        let (ir2, err2) = parseClashIR(yamlEmpty.toArray())
        @Assert(err2.isNone(), true)
        @Assert(ir2.getOrThrow().tls.CustomTrustCert.size, 0)
    }
}
