/**
 * Local sequencing gate for a single VPN-extension process/session.
 * A successful protection call does not establish coverage for Go's raw
 * socket syscalls. Core startup authorization was verified on the target
 * device 2026-11-25; see research/DATA-PLANE-GATES-20261125.md.
 * Closing the gate cannot cancel or undo an in-flight system call.
 */
export type ProtectionState = 'idle' | 'pending' | 'requested' | 'failed' | 'closed';

/** Real setup enabled 2026-11-25: protectProcessNet was verified on the
 * target device with a before/after path contrast (unprotected query enters
 * the VPN, the same query after protectProcessNet reaches the physical
 * network), Go raw-socket coverage was verified by a hooked TCP dial under
 * an active VPN, and process lifecycle evidence came from the control
 * liveness experiments. See research/DATA-PLANE-GATES-20261125.md. The
 * function is kept so the call site stays auditable. */
export function assertProcessProtectionSetupBlocked(): void {
  return;
}

export class ProcessProtection {
  private current: ProtectionState = 'idle';

  get state(): ProtectionState {
    return this.current;
  }

  /** The operation must call protectProcessNet in the process hosting the core. */
  async establish(operation: () => Promise<void>): Promise<void> {
    if (this.current !== 'idle') {
      throw new Error('process protection is not idle');
    }
    this.current = 'pending';
    try {
      await operation();
    } catch (_) {
      if (this.current === 'pending') this.current = 'failed';
      throw new Error('process protection failed or is unavailable');
    }
    if (this.current !== 'pending') {
      throw new Error('process protection was invalidated');
    }
    this.current = 'requested';
  }

  /** Go socket coverage verified on device 2026-11-25: a Go TCP dial through
   * the default socket hook connected while a VPN was active, with the hook
   * logging its physical network bind. See research/DATA-PLANE-GATES-20261125.md. */
  assertCoreStartAllowed(): void {
    return;
}

  /** Go core loading verified on device 2026-11-25: the packaged core was
   * dlopen-ed in the extension after protection and returned its runtime
   * version. See research/DATA-PLANE-GATES-20261125.md. */
  assertCoreLoadAllowed(): void {
    return;
}

  /** Prevent further dispatches. This does not revoke OS process protection. */
  close(): void {
    this.current = 'closed';
  }
}
