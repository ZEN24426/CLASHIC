package mortis_ctl.hub

import mortis_ctl.config
import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.{Test, TestCase, Expect}

@Test
class ConfigBomCrlfTests {
    @TestCase
    func parseStripsUtf8BomAndHandlesCrlf() {
        let body = "mixed-port: 17890\r\n" +
            "allow-lan: false\r\n" +
            "mode: rule\r\n" +
            "log-level: info\r\n" +
            "proxies: []\r\n" +
            "proxy-groups: []\r\n" +
            "rules:\r\n" +
            "  - MATCH,DIRECT\r\n"
        let raw = body.toArray()
        let buf = ArrayList<Byte>(raw.size + 3)
        buf.add(0xEF)
        buf.add(0xBB)
        buf.add(0xBF)
        for (b in raw) {
            buf.add(b)
        }
        let (cfgOpt, err) = config.Parse(buf.toArray())
        @Expect(err.isNone())
        @Expect(cfgOpt.isSome())
        let cfg = cfgOpt.getOrThrow()
        @Expect(cfg.General.Inbound.MixedPort, 17890)
    }

    @TestCase
    func parseEmptySectionsWithBomAndCrlf() {
        let body = "\r\nmixed-port: 18890\r\n\r\nproxies:\r\nproxy-groups:\r\nrules:\r\n"
        let raw = body.toArray()
        let buf = ArrayList<Byte>(raw.size + 3)
        buf.add(0xEF)
        buf.add(0xBB)
        buf.add(0xBF)
        for (b in raw) {
            buf.add(b)
        }
        let (cfgOpt, err) = config.Parse(buf.toArray())
        @Expect(err.isNone())
        @Expect(cfgOpt.isSome())
        @Expect(cfgOpt.getOrThrow().General.Inbound.MixedPort, 18890)
    }
}
