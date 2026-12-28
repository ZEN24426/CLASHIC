package raana_clash

import std.collection.{ArrayList, HashMap}
import std.unittest.*
import std.unittest.testmacro.*
import mutsumi_contract.{clearYamlCodecs, decodeYamlPayload, encodeYamlPayload, isYamlCodecRegistered}

@Test
public class CodecInversionTests {
    @TestCase
    public func testUnregisteredErrorAndRegisteredYamlDecode() {
        clearYamlCodecs()
        @Expect(isYamlCodecRegistered(), false)

        var gotErr = ""
        try {
            let _ = decodeYamlPayload("payload:\n  - DOMAIN,example.com\n")
        } catch (e: Exception) {
            gotErr = e.message
        }
        @Expect(gotErr.contains("YAML provider decoder not registered"), true)

        registerProviderCodecs()
        @Expect(isYamlCodecRegistered(), true)

        let decoded = decodeYamlPayload("payload:\n  - DOMAIN,example.com\n")
        @Expect(decoded is HashMap<String, Any>, true)
        let m = (decoded as HashMap<String, Any>).getOrThrow()
        @Expect(m.contains("payload"), true)

        let encoded = encodeYamlPayload(m)
        @Expect(encoded.contains("DOMAIN,example.com"), true)
    }
}
