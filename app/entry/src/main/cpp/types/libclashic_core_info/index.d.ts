export const goRuntimeVersion: () => string;
export const stopCheckedAsync: (epoch: string, timeoutMs: number) => Promise<number>;
export const lifecycleEpochAsync: () => Promise<string>;
export const cancelLifecycleAsync: () => Promise<string>;
export const startTunAtEpochAsync: (borrowedFd: number, epoch: string) => Promise<number>;
export const startRestrictedTunAtEpochAsync: (borrowedFd: number, epoch: string) => Promise<number>;
export const launchAtEpochAsync: (home: string, secret: string, epoch: string) => Promise<number>;
export interface ClashicBundleEntry { name: ArrayBuffer; data: ArrayBuffer; }
export const launchBundleAtEpochAsync: (doc: ArrayBuffer, resources: ClashicBundleEntry[], geo: ArrayBuffer | null, digest: ArrayBuffer | null, epoch: string, listenerConsent: boolean) => Promise<number>;
export const planRuleResourcesAsync: (doc: ArrayBuffer, epoch: string, listenerConsent: boolean) => Promise<ArrayBuffer>;
export const fetchProtectedRuleAsync: (url: ArrayBuffer, behavior: number, epoch: string) => Promise<ArrayBuffer>;
export const cancelProtectedRuleFetchAsync: (epoch: string) => Promise<number>;
export const checkHealthAtEpochAsync: (epoch: string, groupIndex: number, timeoutMs: number) => Promise<number>;
export const cancelHealthAtEpochAsync: (epoch: string) => Promise<number>;
export const setDisabledNodesAtEpochAsync: (names: ArrayBuffer[], epoch: string) => Promise<number>;
export const nodeRuntimeAtEpochAsync: (epoch: string, operation: number, node: ArrayBuffer, timeoutMs: number) => Promise<ArrayBuffer>;
