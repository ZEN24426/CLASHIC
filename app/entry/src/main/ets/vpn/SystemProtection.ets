import { ProcessProtection } from './ProcessProtection';

export interface ProcessProtectionHandle { protectProcessNet(): Promise<void>; }

/**
 * Adapter for the VPN extension process. Call before loading or starting the
 * core in the same verified process. Protection was verified on the target
 * device 2026-11-25: protectProcessNet contrast, hooked Go dial physical
 * bind, and process lifecycle evidence.
 * See research/DATA-PLANE-GATES-20261125.md.
 * A successful Promise is not proof every socket is protected: the public
 * OpenHarmony socket hook can report later protection errors only via logs.
 */
export class SystemProtection {
  private gate: ProcessProtection = new ProcessProtection();

  async establish(connection: ProcessProtectionHandle): Promise<void> {
    await this.gate.establish((): Promise<void> => connection.protectProcessNet());
  }

  assertCoreStartAllowed(): void {
    this.gate.assertCoreStartAllowed();
  }

  assertCoreLoadAllowed(): void {
    this.gate.assertCoreLoadAllowed();
  }

  close(): void {
    this.gate.close();
  }
}
