export type VaultKind = 'marker' | 'payload';
export class HuksCipher {
  constructor(scope: string);
  hasKey(): Promise<boolean>;
  createKey(): Promise<void>;
  seal(kind: VaultKind, plain: Uint8Array): Promise<Uint8Array>;
  open(kind: VaultKind, sealed: Uint8Array): Promise<Uint8Array>;
}
