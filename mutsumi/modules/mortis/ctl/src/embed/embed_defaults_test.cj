package mortis_ctl.embed

import std.unittest.*
import std.unittest.testmacro.*

import mortis_ctl.config

@Test
class EmbedDefaultsTests {
    @TestCase
    func applyEmbedDefaultsDisablesTunOnly() {
        let cfg = config.Config()
        cfg.General.Inbound.Tun.Enable = true
        applyEmbedDefaults(cfg)
        @Assert(!cfg.General.Inbound.Tun.Enable)
        // CLASHIC 差异：不注入 controller/secret 默认（空=无控制器/免鉴权是既有契约）。
        @Assert(cfg.Controller.ExternalController == "")
        @Assert(cfg.Controller.Secret == "")
    }

    @TestCase
    func applyEmbedDefaultsNeverOverwritesExplicitValues() {
        let cfg = config.Config()
        cfg.Controller.ExternalController = "127.0.0.1:29777"
        cfg.Controller.Secret = "keepme"
        applyEmbedDefaults(cfg)
        @Assert(cfg.Controller.ExternalController == "127.0.0.1:29777")
        @Assert(cfg.Controller.Secret == "keepme")
        @Assert(!cfg.General.Inbound.Tun.Enable)
    }
}
