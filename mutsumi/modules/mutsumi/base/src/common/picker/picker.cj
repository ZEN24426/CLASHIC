package mutsumi_base.common.picker

import std.sync.{Condition, Mutex}
import mutsumi_base.common.context

public class Picker<T> {
    let ctx: context.CancelContext
    let mu: Mutex = Mutex()
    let cond: Condition
    var pending: Int64 = 0
    var resultOpt: Option<T> = None
    var errOpt: Option<Exception> = None
    var cancelDone: Bool = false

    public init(ctx: context.CancelContext) {
        this.ctx = ctx
        this.mu.lock()
        this.cond = this.mu.condition()
        this.mu.unlock()
    }

    func cancelInternal(): Unit {
        var need = false
        mu.lock()
        if (!cancelDone) {
            cancelDone = true
            need = true
        }
        mu.unlock()
        if (need) {
            ctx.Cancel()
        }
    }

    // 首个有效结果到达即刻唤醒返回并取消子 ctx，不死等落败的慢协程。
    public func Wait(): Option<T> {
        while (true) {
            mu.lock()
            if (resultOpt.isSome()) {
                let r = resultOpt
                mu.unlock()
                cancelInternal()
                return r
            }
            if (pending == 0) {
                mu.unlock()
                cancelInternal()
                return None
            }
            mu.unlock()

            if (ctx.Done()) {
                cancelInternal()
                mu.lock()
                let r = resultOpt
                mu.unlock()
                return r
            }

            mu.lock()
            if (resultOpt.isNone() && pending > 0) {
                cond.wait(timeout: Duration.millisecond * 20)
            }
            mu.unlock()
        }
        return None
    }

    public func Error(): Option<Exception> {
        mu.lock()
        let e = errOpt
        mu.unlock()
        return e
    }

    public func Go(f: () -> (T, Option<Exception>)): Unit {
        mu.lock()
        pending += 1
        mu.unlock()
        spawn {
            try {
                let (ret, err) = f()
                if (err.isNone()) {
                    var won = false
                    mu.lock()
                    if (resultOpt.isNone()) {
                        resultOpt = Some(ret)
                        won = true
                        cond.notifyAll()
                    }
                    mu.unlock()
                    if (won) {
                        cancelInternal()
                    }
                } else {
                    mu.lock()
                    if (errOpt.isNone()) {
                        errOpt = err
                    }
                    mu.unlock()
                }
            } catch (ex: Exception) {
                mu.lock()
                if (errOpt.isNone()) {
                    errOpt = Some(ex)
                }
                mu.unlock()
            } finally {
                mu.lock()
                pending -= 1
                if (pending == 0) {
                    cond.notifyAll()
                }
                mu.unlock()
            }
        }
    }

    public func Close(): Unit {
        cancelInternal()
    }
}

public func WithContext<T>(ctx: context.Context): (Picker<T>, context.CancelContext) {
    let (c, _) = context.WithCancel(ctx)
    return (Picker<T>(c), c)
}

public func WithTimeout<T>(ctx: context.Context, timeout: Duration): (Picker<T>, context.CancelContext) {
    let (c, _) = context.WithTimeout(ctx, timeout)
    return (Picker<T>(c), c)
}
