package clashic.vpn

import clashic.subscription.RegionId

/** 扩展会话启动结果（VpnExtensionControl.ts 的 ExtensionStartResult 移植）：
 * active=确认活动；unavailable=前置条件不满足未分发；cancelled=确认未分发即取消；
 * uncertain=分发过或证据不足，绝不收窄；busy=忙。 */
public enum ExtensionStartResult {
    Active | Unavailable | Cancelled | Uncertain | Busy
}

extend ExtensionStartResult {
    public operator func ==(rhs: ExtensionStartResult): Bool {
        match ((this, rhs)) {
            case (Active, Active) => true
            case (Unavailable, Unavailable) => true
            case (Cancelled, Cancelled) => true
            case (Uncertain, Uncertain) => true
            case (Busy, Busy) => true
            case _ => false
        }
    }

    public operator func !=(rhs: ExtensionStartResult): Bool {
        !(this == rhs)
    }
}

/** 会话取消结果：只有显式 cancelled 才能收窄语义，其余一律 uncertain。 */
public enum ExtensionCancelResult {
    Cancelled | Uncertain
}

extend ExtensionCancelResult {
    public operator func ==(rhs: ExtensionCancelResult): Bool {
        match ((this, rhs)) {
            case (Cancelled, Cancelled) => true
            case (Uncertain, Uncertain) => true
            case _ => false
        }
    }

    public operator func !=(rhs: ExtensionCancelResult): Bool {
        !(this == rhs)
    }
}

/** 扩展会话（VpnExtensionControl.ts 的 ExtensionSession 移植，同步阻塞模型）。
 * start 的 listenerConsent 由工厂闭包固化进会话；调用方在命令分发处
 * 一并传入以保持单一接口形状。 */
public interface ExtensionSession {
    func start(groupIndex: Int64, timeoutMs: Int64, disabled: Array<RegionId>, listenerConsent: Bool): ExtensionStartResult
    func cancel(): ExtensionCancelResult
}
