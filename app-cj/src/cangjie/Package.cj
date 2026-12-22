/**
 * CLASHIC 应用逻辑根包（Cangjie 重写）。
 *
 * 目录结构对应原 ArkTS 工程：
 * - kernel/    内核边界适配（epoch 校验、检查结果形状校验）
 * - 后续批次：subscription/ runtime/ vpn/ vault/ 的逐模块移植。
 *
 * 内核本体（mutsumi）在另一个任务中以 Cangjie 重写，经 kernel_api 包对接。
 */
package clashic
