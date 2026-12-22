/**
 * Offline policy/transaction logic. No production transport or store is
 * provided. Callers MUST NOT supply adapters that do not meet the contracts.
 */
export interface ProfileSnapshot {
  readonly revision: string;
  readonly url: string;
  /** Explicitly approved exact target URLs. They may contain credentials. */
  readonly approvedRedirects: readonly string[];
}

export interface ProfileStore {
  /** Atomically advance the profile generation durably, then return its data. */
  begin(profileId: string): Promise<ProfileSnapshot>;
  /**
   * Atomically check the generation AND commit URL and content together,
   * durably. Return false if stale. Edits, removal and trust changes must also
   * advance generation under the same cross-writer transaction mechanism.
   */
  commit(profileId: string, revision: string, url: string, body: Uint8Array): Promise<boolean>;
}

export interface HttpResponse {
  readonly status: number;
  readonly location: string | null;
  readonly body: Uint8Array;
}

export interface SafeTransport {
  /**
   * Trusted adapter contract, not a property this policy can attest itself:
   * disable redirects, cookies, ambient credentials, proxy and custom headers;
   * enforce limit while streaming; validate public DNS answers BEFORE connect,
   * reject if any are non-global, pin a validated address, and verify TLS/SNI
   * for the original host on every connection. No retry to an unvalidated IP.
   * If any guarantee is unavailable, reject before making a connection.
   */
  get(url: string, limit: number): Promise<HttpResponse>;
}

export interface ContentValidator {
  /** No mutation; accept only a complete, usable subscription document. */
  validate(body: Uint8Array): Promise<boolean>;
}

/** Trusted WHATWG-compatible parser; a device implementation requires its own
 * security and compatibility tests. No platform parser is supplied here. */
export interface ParsedUrl {
  readonly protocol: string;
  readonly username: string;
  readonly password: string;
  readonly hash: string;
  readonly href: string;
  readonly hostname: string;
  readonly origin: string;
  readonly search: string;
}
export interface UrlParser {
  parse(value: string, base?: string): ParsedUrl;
}

export type UpdateResult = 'updated' | 'superseded';
export class MigrationError extends Error {
  constructor(code: string) { super(code); this.name = 'MigrationError'; }
}

const MAX_HOPS = 5;
const MAX_BYTES = 4 * 1024 * 1024;

/** Reject ambiguous and local names, literals, userinfo and non-HTTPS URLs. */
export function checkedUrl(value: string, parser: UrlParser, base?: string): ParsedUrl {
  if (!value || /[\u0000-\u0020\u007f\\]/.test(value) || value.includes('#')) {
    throw new MigrationError('invalid-url');
  }
  if ((/^[a-z][a-z0-9+.-]*:/i.test(value) && !/^https:\/\/[^/?#]+/i.test(value)) ||
      (value.startsWith('//') && !/^\/\/[^/?#]+/.test(value))) {
    throw new MigrationError('invalid-url');
  }
  const rawAuthority = value.match(/^(?:https:)?\/\/([^/?]*)/i);
  if (rawAuthority && rawAuthority[1].includes('@')) throw new MigrationError('invalid-url');
  let parsed: ParsedUrl;
  try { parsed = parser.parse(value, base); }
  catch { throw new MigrationError('invalid-url'); }
  if (parsed.protocol !== 'https:' || parsed.username || parsed.password || parsed.hash) {
    throw new MigrationError('invalid-url');
  }
  // Reject even empty userinfo such as https://@example.com.
  const authority = parsed.href.slice('https://'.length).split('/')[0];
  if (authority.includes('@')) throw new MigrationError('invalid-url');
  const host = parsed.hostname;
  const labels = host.split('.');
  if (host.endsWith('.') || labels.length < 2 || host.length > 253 ||
      labels.some(label => !/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label)) ||
      /^(?:\d+\.)*\d+$/.test(host) ||
      ['local', 'localhost', 'localdomain', 'internal', 'lan', 'home', 'arpa', 'onion'].includes(labels[labels.length - 1])) {
    throw new MigrationError('invalid-url');
  }
  return parsed;
}

export async function updateSubscription(
  profileId: string, store: ProfileStore, transport: SafeTransport, validator: ContentValidator, parser: UrlParser
): Promise<UpdateResult> {
  let snapshot: ProfileSnapshot;
  try { snapshot = await store.begin(profileId); }
  catch { throw new MigrationError('store-failed'); }
  if (!snapshot || typeof snapshot.revision !== 'string' || !snapshot.revision ||
      typeof snapshot.url !== 'string' || !Array.isArray(snapshot.approvedRedirects) ||
      snapshot.approvedRedirects.length > 64 || snapshot.approvedRedirects.some(value => typeof value !== 'string')) {
    throw new MigrationError('invalid-profile');
  }
  const initial = checkedUrl(snapshot.url, parser);
  const allowed = snapshot.approvedRedirects.map(value => checkedUrl(value, parser).href);
  let current = initial;
  let allPermanent = true;
  let redirects = 0;
  const visited: string[] = [];
  while (true) {
    if (visited.includes(current.href)) throw new MigrationError('redirect-loop');
    visited.push(current.href);
    let response: HttpResponse;
    try { response = await transport.get(current.href, MAX_BYTES); }
    catch { throw new MigrationError('transport-failed'); }
    if (response.status === 200) {
      if (!(response.body instanceof Uint8Array)) throw new MigrationError('invalid-content');
      if (response.body.length > MAX_BYTES) throw new MigrationError('content-too-large');
      let valid = false;
      try { valid = await validator.validate(response.body); }
      catch { throw new MigrationError('invalid-content'); }
      if (!valid) throw new MigrationError('invalid-content');
      // Any temporary redirect makes the whole chain non-persistent.
      const nextUrl = allPermanent && redirects > 0 ? current.href : snapshot.url;
      try {
        return await store.commit(profileId, snapshot.revision, nextUrl, response.body) ? 'updated' : 'superseded';
      } catch { throw new MigrationError('store-failed'); }
    }
    if (![301, 302, 303, 307, 308].includes(response.status) || response.location === null) {
      throw new MigrationError('http-failed');
    }
    if (++redirects > MAX_HOPS) throw new MigrationError('too-many-redirects');
    if (response.status !== 301 && response.status !== 308) allPermanent = false;
    const next = checkedUrl(response.location, parser, current.href);
    // Even on the original origin, a query can contain a bearer credential.
    // Exact URL approval also covers tokens embedded in cross-origin paths.
    if ((next.origin !== initial.origin || next.search !== '') && !allowed.includes(next.href)) {
      throw new MigrationError('approval-required');
    }
    current = next;
  }
}
