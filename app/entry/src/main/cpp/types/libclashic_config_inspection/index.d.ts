export const check: (input: ArrayBuffer) => Promise<string>;
export const tryVaultLock: (appVaultRoot: string) => number;
export const releaseVaultLock: () => number;
export const createVaultTemp: (directory: string, name: string, token: string) => number;
export const getNodeNames: (input: ArrayBuffer) => Promise<string[]>;
