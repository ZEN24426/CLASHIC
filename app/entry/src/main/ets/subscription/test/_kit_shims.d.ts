declare module '@kit.ArkTS' {
  export namespace util {
    export const TextEncoder: any;
    export function generateRandomUUID(): string;
  }
  export namespace url {
    export function parse(value: string, base?: string): any;
  }
}
declare module '@kit.CryptoArchitectureKit' {
  export namespace cryptoFramework {
    export type Md = any;
    export type Random = any;
    export type DataBlob = any;
    export function createMd(algorithm: string): any;
    export function createRandom(): any;
  }
}
declare module '@kit.AbilityKit' {
  export namespace common {
    export type Context = any;
  }
}
declare module '@kit.ArkData' {
  export namespace preferences {
    export type Preferences = any;
    export type Options = any;
    export const StorageType: any;
    export function isStorageTypeSupported(type: any): boolean;
    export function removePreferencesFromCache(context: any, options: any): Promise<void>;
    export function getPreferences(context: any, options: any): Promise<any>;
  }
}
declare module '@kit.CoreFileKit' {
  export namespace fileIo {
    export type File = any;
    export const OpenMode: any;
    export function mkdir(path: string, recursive: boolean): Promise<void>;
    export function lstat(path: string): Promise<any>;
    export function stat(path: string): Promise<any>;
    export function open(path: string, mode: any): Promise<any>;
    export function read(fd: number, buffer: any, options?: any): Promise<number>;
    export function write(fd: number, buffer: any): Promise<number>;
    export function fsync(fd: number): Promise<void>;
    export function close(file: any): Promise<void>;
    export function rename(oldPath: string, newPath: string): Promise<void>;
    export function unlink(path: string): Promise<void>;
    export function rmdir(path: string): Promise<void>;
    export function listFile(path: string, options?: any): Promise<string[]>;
  }
}
declare module '@kit.BasicServicesKit' {
  export type BusinessError = any;
}
declare module '@kit.NetworkKit' {
  export namespace http {
    export type HttpRequest = any;
    export type HttpRequestOptions = any;
    export type HttpResponse = any;
    export const RequestMethod: any;
    export const HttpDataType: any;
    export function createHttp(): any;
  }
}
declare module '@kit.UniversalKeystoreKit' {
  export namespace huks {
    export type HuksOptions = any;
    export type HuksParam = any;
    export const HuksTag: any;
    export const HuksKeyAlg: any;
    export const HuksKeySize: any;
    export const HuksKeyPurpose: any;
    export const HuksKeyPadding: any;
    export const HuksCipherMode: any;
    export function hasKeyItem(alias: string, options: any): Promise<boolean>;
    export function generateKeyItem(alias: string, options: any): Promise<void>;
    export function initSession(alias: string, options: any): Promise<any>;
    export function finishSession(handle: number, options: any): Promise<any>;
    export function abortSession(handle: number, options: any): Promise<void>;
  }
}
declare module '@kit.ScanKit' {
  export namespace scanBarcode {
    export type ScanOptions = any;
    export type ScanResult = any;
    export function startScanForResult(context: any, options: any): Promise<any>;
  }
  export namespace scanCore {
    export const ScanType: any;
  }
}
declare module 'libclashic_config_inspection.so' {
  export const check: (input: any) => Promise<string>;
  export const startPreflight: (input: ArrayBuffer, approved: boolean) => Promise<{ stage: number; dnsForms: number; filterCause: number; policyCause: number; topCause: number }>;
  export const tryVaultLock: (appVaultRoot: string) => number;
  export const releaseVaultLock: () => number;
  export const createVaultTemp: (directory: string, name: string, token: string) => number;
  export const getNodeNames: (input: ArrayBuffer) => Promise<string[]>;
}
