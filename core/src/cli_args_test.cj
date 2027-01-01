package clashiccore

// 工单 C-41d 的单测面：CLI 入口参数分类（--help / -h / --version / -v / --standalone / mcp / 裸目标）。
// 只覆盖纯函数 classifyCliArgs，零进程、零 IO。

import std.unittest.*
import std.unittest.testmacro.*

@Test class CliArgsTests {
    @TestCase func testHelpFlags() {
        for (flag in ["--help", "-h"]) {
            match (classifyCliArgs([flag])) {
                case Help =>
                    @Assert(true, true)
                case _ =>
                    @Assert(false, true)
            }
        }
        // 旗标只在首位生效，其余位置仍按原有「裸目标」路径处理。
        match (classifyCliArgs(["mcp", "--help"])) {
            case RunMcp =>
                @Assert(true, true)
            case _ =>
                @Assert(false, true)
        }
    }

    @TestCase func testVersionFlags() {
        for (flag in ["--version", "-v"]) {
            match (classifyCliArgs([flag])) {
                case Version =>
                    @Assert(true, true)
                case _ =>
                    @Assert(false, true)
            }
        }
        // --version 必须区别于 mcp 的 --controller 等旗标：非首位不吞掉子命令。
        match (classifyCliArgs(["mcp", "--version"])) {
            case RunMcp =>
                @Assert(true, true)
            case _ =>
                @Assert(false, true)
        }
    }

    @TestCase func testVersionStringMatchesCoreVersion() {
        @Assert(CLASHIC_CORE_VERSION, "2.1.1")
    }

    @TestCase func testMcpSubcommand() {
        match (classifyCliArgs(["mcp"])) {
            case RunMcp =>
                @Assert(true, true)
            case _ =>
                @Assert(false, true)
        }
        match (classifyCliArgs(["mcp", "--controller", "http://127.0.0.1:19097", "--allow-reload"])) {
            case RunMcp =>
                @Assert(true, true)
            case _ =>
                @Assert(false, true)
        }
    }

    @TestCase func testStandaloneSubcommand() {
        match (classifyCliArgs(["--standalone", "C:\\cfg\\config.yaml"])) {
            case RunStandalone(p) =>
                @Assert(p, "C:\\cfg\\config.yaml")
            case _ =>
                @Assert(false, true)
        }
        match (classifyCliArgs(["--standalone", "./config.yaml"])) {
            case RunStandalone(p) =>
                @Assert(p, "./config.yaml")
            case _ =>
                @Assert(false, true)
        }
    }

    @TestCase func testBareTargetAndEmptyArgs() {
        match (classifyCliArgs([])) {
            case Usage =>
                @Assert(true, true)
            case _ =>
                @Assert(false, true)
        }
        match (classifyCliArgs(["/tmp/clashic.sock"])) {
            case ConnectIpc(t) =>
                @Assert(t, "/tmp/clashic.sock")
            case _ =>
                @Assert(false, true)
        }
        match (classifyCliArgs(["7890"])) {
            case ConnectIpc(t) =>
                @Assert(t, "7890")
            case _ =>
                @Assert(false, true)
        }
        // 向后兼容：--standalone 缺路径 / 未知旗标，仍与加旗标之前一致地落到裸目标连接分支。
        match (classifyCliArgs(["--standalone"])) {
            case ConnectIpc(t) =>
                @Assert(t, "--standalone")
            case _ =>
                @Assert(false, true)
        }
        match (classifyCliArgs(["--nope"])) {
            case ConnectIpc(t) =>
                @Assert(t, "--nope")
            case _ =>
                @Assert(false, true)
        }
    }
}
