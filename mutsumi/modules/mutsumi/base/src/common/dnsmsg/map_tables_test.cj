package mutsumi_base.common.dnsmsg

import std.unittest.*
import std.unittest.testmacro.*

@Test
class DnsmsgStaticMapTablesTests {
    @TestCase
    func forwardTablesExactCountsAndEntries() {
        @Assert(TypeToString.size, 87)
        @Assert(TypeToString.get(TypeA).getOrThrow(), "A")
        @Assert(TypeToString.get(TypeAAAA).getOrThrow(), "AAAA")
        @Assert(TypeToString.get(TypeNSAPPTR).getOrThrow(), "NSAP-PTR")
        @Assert(TypeToString.get(TypeNone).getOrThrow(), "None")
        @Assert(ClassToString.size, 6)
        @Assert(ClassToString.get(ClassINET).getOrThrow(), "IN")
        @Assert(OpcodeToString.size, 5)
        @Assert(OpcodeToString.get(OpcodeQuery).getOrThrow(), "QUERY")
        @Assert(RcodeToString.size, 19)
        @Assert(RcodeToString.get(RcodeYXDomain).getOrThrow(), "YXDOMAIN")
        @Assert(RcodeToString.get(RcodeBadSig).getOrThrow(), "BADSIG")
        @Assert(RcodeToString.get(RcodeSuccess).getOrThrow(), "NOERROR")
        @Assert(CertTypeToString.size, 10)
        @Assert(CertTypeToString.get(CertSPKI).getOrThrow(), "SPKI")
        @Assert(AlgorithmToString.size, 16)
        @Assert(AlgorithmToString.get(RSASHA512).getOrThrow(), "RSASHA512")
        @Assert(HashToString.size, 5)
        @Assert(HashToString.get(SHA384).getOrThrow(), "SHA384")
        @Assert(ExtendedErrorCodeToString.size, 31)
        @Assert(ExtendedErrorCodeToString.get(ExtendedErrorCodeInvalidQueryType).getOrThrow(), "Invalid Query Type")
        @Assert(svcbKeyToStringMap.size, 9)
        @Assert(svcbStringToKeyMap.size, 9)
    }

    @TestCase
    func reverseAndHelperLookupsRoundTrip() {
        @Assert(StringToType.get("AAAA").getOrThrow(), TypeAAAA)
        @Assert(StringToClass.get("IN").getOrThrow(), ClassINET)
        @Assert(StringToOpcode.get("QUERY").getOrThrow(), OpcodeQuery)
        @Assert(StringToCertType.get("SPKI").getOrThrow(), CertSPKI)
        @Assert(StringToAlgorithm.get("ED25519").getOrThrow(), ED25519)
        @Assert(StringToExtendedErrorCode.get("No Reachable Authority").getOrThrow(), ExtendedErrorCodeNoReachableAuthority)
        @Assert(svcbStringToKeyMap.get("ech").getOrThrow(), SVCB_ECHCONFIG)
        @Assert(svcbKeyToString(SVCB_ALPN), "alpn")
        @Assert(svcbKeyToString(65400), "key65400")
        @Assert(svcbKeyToString(65535), "")
    }
}
