import { util } from '@kit.ArkTS';
import type { VaultTransaction } from '../vault/VaultTransaction';

/** One saved panel login for README subscription re-query. Credentials are
 * stored only inside the encrypted readme vault; the publish page URL is kept
 * so the panel entry can be re-discovered later. */
export interface ReadmePanelAccount {
  origin: string;
  email: string;
  password: string;
  source: string;
}

export const MAX_README_ACCOUNTS: number = 8;
const MAX_ORIGIN_CHARS = 255;
const MAX_EMAIL_CHARS = 320;
const MAX_PASSWORD_CHARS = 1024;
const MAX_SOURCE_CHARS = 2048;
const MAX_ACCOUNT_BYTES = 16 * 1024;

interface StoredAccounts {
  version: number;
  accounts: ReadmePanelAccount[];
}

const ORIGIN_PATTERN: RegExp = /^https:\/\/[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*(?::\d{2,5})?$/i;
const EMAIL_PATTERN: RegExp = /^[^\s@\u0000-\u001f\u007f]+@[^\s@\u0000-\u001f\u007f]+$/;
const SOURCE_PATTERN: RegExp = /^https:\/\/[^\s\u0000-\u001f\u007f]+$/i;

export function validReadmeOrigin(value: string): boolean {
  return typeof value === 'string' && value.length > 0 && value.length <= MAX_ORIGIN_CHARS &&
    ORIGIN_PATTERN.test(value);
}

export function validReadmeEmail(value: string): boolean {
  return typeof value === 'string' && value.length > 0 && value.length <= MAX_EMAIL_CHARS &&
    EMAIL_PATTERN.test(value);
}

export function validReadmePassword(value: string): boolean {
  return typeof value === 'string' && value.length > 0 && value.length <= MAX_PASSWORD_CHARS &&
    !value.includes('\u0000');
}

export function validReadmeSource(value: string): boolean {
  return typeof value === 'string' && (value === '' ||
    (value.length <= MAX_SOURCE_CHARS && SOURCE_PATTERN.test(value)));
}

export function validReadmeAccount(value: ReadmePanelAccount): boolean {
  return validReadmeOrigin(value.origin) && validReadmeEmail(value.email) &&
    validReadmePassword(value.password) && validReadmeSource(value.source);
}

/** Parses and validates the vault payload. Every field is re-checked so a
 * tampered or legacy record can never reach the login form. */
export function parseReadmeAccounts(raw: string): ReadmePanelAccount[] {
  let stored: StoredAccounts;
  try {
    stored = JSON.parse(raw) as StoredAccounts;
  } catch (_) {
    return [];
  }
  if (stored === null || typeof stored !== 'object' || Array.isArray(stored) ||
    stored.version !== 1 || !Array.isArray(stored.accounts)) {
    return [];
  }
  const seen: Set<string> = new Set<string>();
  const result: ReadmePanelAccount[] = [];
  for (const entry of stored.accounts) {
    if (result.length >= MAX_README_ACCOUNTS) break;
    if (entry === null || typeof entry !== 'object' || Array.isArray(entry) ||
      !validReadmeAccount(entry) || seen.has(entry.origin)) {
      continue;
    }
    seen.add(entry.origin);
    result.push({ origin: entry.origin, email: entry.email, password: entry.password, source: entry.source });
  }
  return result;
}

export function serializeReadmeAccounts(accounts: ReadmePanelAccount[]): string {
  const stored: StoredAccounts = { version: 1, accounts };
  return JSON.stringify(stored);
}

/** Encrypted account list for README panel logins. One account per panel
 * origin; saving an existing origin replaces it. All writes go through the
 * same two-slot transaction vault as profiles. */
export class ReadmeAccountStore {
  private readonly vault: VaultTransaction;

  constructor(vault: VaultTransaction) {
    this.vault = vault;
  }

  async list(): Promise<ReadmePanelAccount[]> {
    const result = await this.vault.load();
    if (result.status !== 'ready' || result.data === undefined) return [];
    try {
      return parseReadmeAccounts(new util.TextDecoder().decodeToString(result.data));
    } catch (_) {
      return [];
    } finally {
      result.data.fill(0);
    }
  }

  /** Upserts one account keyed by panel origin. Returns false when the vault
   * rejected the write or the account would exceed the storage bounds. */
  async save(account: ReadmePanelAccount): Promise<boolean> {
    if (!validReadmeAccount(account)) return false;
    const accounts = await this.list();
    const kept = accounts.filter((item: ReadmePanelAccount): boolean => item.origin !== account.origin);
    kept.unshift(account);
    if (kept.length > MAX_README_ACCOUNTS) return false;
    return await this.commit(kept);
  }

  async remove(origin: string): Promise<boolean> {
    if (!validReadmeOrigin(origin)) return false;
    const accounts = await this.list();
    const kept = accounts.filter((item: ReadmePanelAccount): boolean => item.origin !== origin);
    if (kept.length === accounts.length) return false;
    return await this.commit(kept);
  }

  private async commit(accounts: ReadmePanelAccount[]): Promise<boolean> {
    const payload = new util.TextEncoder().encodeInto(serializeReadmeAccounts(accounts));
    if (payload.length === 0 || payload.length > MAX_ACCOUNT_BYTES) {
      payload.fill(0);
      return false;
    }
    const result = await this.vault.save(payload);
    payload.fill(0);
    return result.status === 'saved';
  }
}
