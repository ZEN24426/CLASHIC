/**
 * CLASHIC 内核适配层根包。
 *
 * 本目录是全仓唯一允许 import 内核（mortis_ctl / mutsumi_*）的地方：
 * - kernel/frozen    冻结面账（提交、SDK、QuicTLS 符号面、缺口编号）
 * - kernel/envmap    CLASHIC_* -> CLASH_* 环境变量映射（内核侧串是冻结的，不能改）
 * - kernel/gate      配置硬闸（fail-closed，不做静默改写）
 * - kernel/lifecycle 嵌入式 Start / Reload / AttachTun / Stop
 *
 * 依赖指向单点在 adapter/kernel.path，由 scripts/sync-deps.sh 生成到各 cjpm.toml。
 */
package clashic_adapter
