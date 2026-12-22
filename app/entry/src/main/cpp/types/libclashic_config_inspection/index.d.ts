export const check: (input: ArrayBuffer) => Promise<string>;
export const startPreflight: (input: ArrayBuffer, approved: boolean) => Promise<{ stage: number; dnsForms: number; filterCause: number; policyCause: number; topCause: number }>;
export const tryVaultLock: (appVaultRoot: string) => number;
export const releaseVaultLock: () => number;
export const createVaultTemp: (directory: string, name: string, token: string) => number;
export const getNodeNames: (input: ArrayBuffer) => Promise<string[]>;
