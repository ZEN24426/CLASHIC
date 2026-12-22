import coreInfo from 'libclashic_core_info.so';

/** No UI entry. A positive result is a completed check, not VPN connectivity. */
export class CoreHealthNative {
  private readonly trace: ((step: number) => void) | undefined;
  constructor(trace?: (step: number) => void) { this.trace = trace; }
  async check(epoch: string, groupIndex: number, timeoutMs: number): Promise<boolean> {
    if (!/^(0|[1-9][0-9]{0,19})$/.test(epoch) || !Number.isSafeInteger(groupIndex) || groupIndex < 0 || groupIndex > 255 ||
      !Number.isSafeInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 60000) throw new Error('health unavailable');
    let result: number;
    try { result = await coreInfo.checkHealthAtEpochAsync(epoch, groupIndex, timeoutMs); }
    catch (error) {
      const text: string = error instanceof Error ? error.message : '';
      if (text === 'invalid health arguments') this.trace?.(240);
      else if (text === 'health unavailable') this.trace?.(241);
      else this.trace?.(242);
      return false;
    }
    if (result !== 1) this.trace?.(250 + (Number.isSafeInteger(result) && result >= 0 && result <= 38 ? result : 0));
    return result === 1;
  }
  async cancel(epoch: string): Promise<boolean> {
    if (!/^(0|[1-9][0-9]{0,19})$/.test(epoch)) throw new Error('health unavailable');
    return await coreInfo.cancelHealthAtEpochAsync(epoch) === 1;
  }
}
