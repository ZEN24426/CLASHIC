package mortis_ctl.hub

import std.collection.HashMap
import std.unittest.*
import std.unittest.testmacro.*
import mortis_ctl.config
import mortis_ctl.hub.route
import raana_clash

@Test
public class RaanaReportHubTests {
    @TestCase
    public func testEmptyAndDirtyTranslationReportJson() {
        // Empty report before any config is loaded
        config.SetLatestReport(raana_clash.TranslationReport())
        let emptyJson = config.GetLatestReportJson()
        @Expect(emptyJson.contains("\"total_proxies\":0"), true)
        @Expect(emptyJson.contains("\"accepted_proxies\":0"), true)
        @Expect(emptyJson.contains("\"skipped_proxies\":[]"), true)
        @Expect(emptyJson.contains("\"pruned_groups\":[]"), true)

        // Parse config with 1 valid ss node + 1 unsupported vless xhttp stream-up node + 1 all-dirty group
        let yaml = """
mixed-port: 17891
external-controller: 127.0.0.1:19091
proxies:
  - name: "ok-ss"
    type: ss
    server: 127.0.0.1
    port: 8388
    cipher: aes-128-gcm
    password: "secret"
  - name: "bad-xhttp"
    type: vless
    server: example.com
    port: 443
    uuid: 00000000-0000-0000-0000-000000000000
    network: xhttp
    xhttp-opts:
      mode: stream-up
proxy-groups:
  - name: "ONLY-DIRTY"
    type: select
    proxies:
      - "bad-xhttp"
rules:
  - MATCH,ONLY-DIRTY
"""
        let (_, err) = config.Parse(yaml.toArray())
        @Expect(err.isNone(), true)

        let repJson = config.GetLatestReportJson()
        @Expect(repJson.contains("\"total_proxies\":2"), true)
        @Expect(repJson.contains("\"accepted_proxies\":1"), true)
        @Expect(repJson.contains("\"name\":\"bad-xhttp\""), true)
        @Expect(repJson.contains("\"group_name\":\"ONLY-DIRTY\""), true)
        @Expect(repJson.contains("\"removed_proxies\":1"), true)
        @Expect(repJson.contains("\"fallback_direct\":true"), true)
    }

    @TestCase
    public func testVersionPayloadIncludesComponents() {
        let v = route.VersionPayloadMap()
        @Expect(v.contains("meta"), true)
        @Expect(v.contains("version"), true)
        @Expect(v.contains("raana"), true)
        @Expect((v.get("raana").getOrThrow() as String).getOrThrow(), raana_clash.RAANA_CLASH_VERSION)
        @Expect(v.contains("snapshot_schema_version"), true)
        @Expect((v.get("snapshot_schema_version").getOrThrow() as Int64).getOrThrow(), raana_clash.IR_SNAPSHOT_SCHEMA_VERSION)
        @Expect(v.contains("xhttp"), true)
        @Expect((v.get("xhttp").getOrThrow() as Bool).getOrThrow(), true)

        let comps = (v.get("components").getOrThrow() as HashMap<String, Any>).getOrThrow()
        @Expect(comps.contains("mutsumi"), true)
        @Expect(comps.contains("mortis"), true)
        @Expect(comps.contains("raana_pal"), true)
        @Expect(comps.contains("raana_clash"), true)
    }
}
