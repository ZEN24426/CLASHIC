package clashic.vpn

import clashic.subscription.ListenerChoiceReader

/** store 在读取并派发快照之前串行化待写并锁定后续变更。
 *  这不建立 VPN 存活，也不允许跨进程重启解锁。 */
public interface ListenerChoiceTarget<T> {
    func start(groupIndex: Int64, timeoutMs: Int64, listenerConsent: Bool): T
}

/** 快照经 reader 串行读取后派发给 target.start；isCurrent 为假时抛
 *  'start cancelled'（TS 中 typeof choice 检查由仓颉类型系统保证，跳过）。 */
public func startWithListenerChoice<T>(reader: ListenerChoiceReader, target: ListenerChoiceTarget<T>,
    groupIndex: Int64, timeoutMs: Int64, isCurrent!: Option<() -> Bool> = None): T {
    return reader.startWithSnapshot({ choice: Bool =>
        match (isCurrent) {
            case Some(current) =>
                if (!current()) {
                    throw Exception("start cancelled")
                }
            case None => ()
        }
        return target.start(groupIndex, timeoutMs, choice)
    })
}
