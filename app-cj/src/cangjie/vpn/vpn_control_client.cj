package clashic.vpn

/**
 * UI 进程控制客户端（原 vpn/VpnControlClient.ts）。
 *
 * 本文件先移植 reconcilePriorVpnStart；VpnControlClient 类与
 * VpnExtensionControl 在后续批次移植。
 */

/** 前置 VPN 起动对账端口：日志是权威，通知只是唤醒提示。 */
public interface PriorVpnStartPorts {
    func enabled(): Bool
    func hasNoVpn(): Bool
    func readCommand(): Option<VpnControlCommand>
    func readStatus(): Option<VpnControlStatus>
    func writeCommand(command: VpnControlCommand): Unit
    func signalStop(id: String): Unit
    func stopExtension(): Unit
    func trace(step: Int64): Unit
}

/** 对账上次未决的 VPN 起动：仅在系统确无 VPN 且旧代可完整退役时放行。 */
public func reconcilePriorVpnStart(ports: PriorVpnStartPorts): Bool {
    ports.trace(1)
    try {
        if (!ports.enabled()) {
            ports.trace(2)
            return false
        }
        if (!ports.hasNoVpn()) {
            ports.trace(3)
            return false
        }
        ports.trace(4)
        let old = ports.readCommand()
        let status = ports.readStatus()
        if (old.isNone()) {
            var clear = false
            if (status.isNone()) {
                clear = ports.hasNoVpn()
            }
            if (clear) {
                ports.trace(5)
            } else {
                ports.trace(6)
            }
            return clear
        }
        let o = old.getOrThrow()
        if (status.isNone() || (status.getOrThrow()).id != o.id) {
            ports.trace(70)
            return false
        }
        let st = status.getOrThrow()
        if (!validVpnCommand(o) || !validVpnStatus(st)) {
            ports.trace(73)
            return false
        }
        if (st.phase == VpnControlPhase.Starting && o.action == VpnAction.Stop) {
            ports.trace(72)
            return false
        }
        // 历史的 active 报告可能在 VPN 消失后残留；即使 stop 已写入而扩展
        // 从未确认，退役确切旧代前仍须再次确认不存在。
        if (o.action == VpnAction.Start || st.phase == VpnControlPhase.Active) {
            if (st.phase == VpnControlPhase.Active && !ports.hasNoVpn()) {
                ports.trace(71)
                return false
            }
            ports.trace(8)
            try {
                ports.writeCommand(VpnControlCommand(o.id, VpnAction.Stop, o.groupIndex, o.timeoutMs,
                    o.listenerConsent))
                ports.signalStop(o.id)
                ports.trace(9)
            } catch (_) {
                ports.trace(10)
                return false
            }
        }
        // terminal 报告可能先于扩展销毁到达。
        try {
            ports.stopExtension()
            ports.trace(11)
        } catch (_) {
            ports.trace(12)
            return false
        }
        let clear = ports.hasNoVpn()
        if (clear) {
            ports.trace(13)
        } else {
            ports.trace(14)
        }
        return clear
    } catch (_) {
        ports.trace(15)
        return false
    }
}
