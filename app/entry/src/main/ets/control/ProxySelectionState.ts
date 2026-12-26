export class ProxySelectionState {
  private readonly selectedMap: Map<string, string> = new Map();
  private readonly pendingRollback: Map<string, string> = new Map();
  private _delayGeneration: number = 0;

  get delayGeneration(): number { return this._delayGeneration; }

  getSelected(groupName: string): string | null {
    return this.selectedMap.get(groupName) ?? null;
  }

  hasPendingRollback(groupName: string): boolean {
    return this.pendingRollback.has(groupName);
  }

  optimisticSelect(groupName: string, proxyName: string): string {
    const prev = this.selectedMap.get(groupName) ?? '';
    if (!this.pendingRollback.has(groupName)) {
      this.pendingRollback.set(groupName, prev);
    }
    this.selectedMap.set(groupName, proxyName);
    return prev;
  }

  confirmSelection(groupName: string, proxyName?: string): void {
    this.pendingRollback.delete(groupName);
    if (proxyName !== undefined && proxyName.length > 0) {
      this.selectedMap.set(groupName, proxyName);
    }
  }

  rollbackSelection(groupName: string): string | null {
    if (this.pendingRollback.has(groupName)) {
      const prev = this.pendingRollback.get(groupName) ?? '';
      this.pendingRollback.delete(groupName);
      if (!prev) this.selectedMap.delete(groupName);
      else this.selectedMap.set(groupName, prev);
      return prev || null;
    }
    return this.selectedMap.get(groupName) ?? null;
  }

  nextDelayTestGeneration(): number {
    this._delayGeneration++;
    return this._delayGeneration;
  }

  cancelDelayTests(): number {
    this._delayGeneration++;
    return this._delayGeneration;
  }

  isDelayTestGenerationCurrent(gen: number): boolean {
    return gen === this._delayGeneration;
  }
}
