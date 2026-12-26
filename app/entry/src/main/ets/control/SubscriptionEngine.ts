import { ImportPayloadParser } from './ImportPayloadParser.ts';
import { ProfileVault } from './ProfileVault.ts';
import {
  DEFAULT_MAX_REDIRECTS,
  DEFAULT_USER_AGENT,
  MAX_PROFILE_BYTES,
  makeError,
  stripBomAndTrim,
  utf8Decode
} from './types.ts';
import type {
  ControlError,
  HttpRequest,
  HttpTransport,
  TrafficInfo
} from './types.ts';

export interface SubscriptionFetchResult {
  ok: boolean;
  finalUrl: string;
  redirectCount: number;
  byteSize: number;
  traffic: TrafficInfo | null;
  body: Uint8Array;
  error?: ControlError;
}

function headerIgnoreCase(headers: Record<string, string>, name: string): string | undefined {
  const target = name.toLowerCase();
  for (const k of Object.keys(headers)) {
    if (k.toLowerCase() === target) return headers[k];
  }
  return undefined;
}

export class SubscriptionEngine {
  private readonly transport: HttpTransport;
  public readonly maxBytes: number;
  public readonly maxRedirects: number;
  public readonly userAgent: string;

  constructor(
    transport: HttpTransport,
    maxBytes: number = MAX_PROFILE_BYTES,
    maxRedirects: number = DEFAULT_MAX_REDIRECTS,
    userAgent: string = DEFAULT_USER_AGENT
  ) {
    this.transport = transport;
    this.maxBytes = maxBytes;
    this.maxRedirects = maxRedirects;
    this.userAgent = userAgent;
  }

  static isRedirectStatus(statusCode: number): boolean {
    return statusCode === 301 || statusCode === 302 || statusCode === 307 || statusCode === 308;
  }

  static resolveRedirectUrl(currentUrl: string, location: string): string {
    const loc = stripBomAndTrim(location);
    const lower = loc.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) return loc;
    const schemeEnd = currentUrl.indexOf('://');
    if (schemeEnd >= 0) {
      const afterScheme = currentUrl.slice(schemeEnd + 3);
      const slash = afterScheme.indexOf('/');
      const origin = slash >= 0 ? currentUrl.slice(0, schemeEnd + 3 + slash) : currentUrl;
      if (loc.startsWith('/')) return origin + loc;
      const lastSlash = currentUrl.lastIndexOf('/');
      if (lastSlash > schemeEnd + 2) return currentUrl.slice(0, lastSlash + 1) + loc;
      return `${origin}/${loc}`;
    }
    return loc;
  }

  static parseSubscriptionUserinfo(headerValue: string): TrafficInfo | null {
    let upload = 0;
    let download = 0;
    let total = 0;
    let expire = 0;
    let matched = false;
    for (const part of headerValue.split(';')) {
      const eq = part.indexOf('=');
      if (eq < 0) continue;
      const k = part.slice(0, eq).trim().toLowerCase();
      const vStr = part.slice(eq + 1).trim();
      if (!/^\d+(\.\d+)?$/.test(vStr)) continue;
      const v = Math.trunc(Number(vStr));
      if (!Number.isFinite(v)) continue;
      if (k === 'upload') { upload = v; matched = true; }
      else if (k === 'download') { download = v; matched = true; }
      else if (k === 'total') { total = v; matched = true; }
      else if (k === 'expire') { expire = v; matched = true; }
    }
    return matched ? { upload, download, total, expire } : null;
  }

  async fetch(url: string, extraHeaders?: Record<string, string>): Promise<SubscriptionFetchResult> {
    const initial = stripBomAndTrim(url);
    const lower = initial.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return { ok: false, finalUrl: '', redirectCount: 0, byteSize: 0, traffic: null, body: new Uint8Array(0), error: makeError('SUB_INVALID_URL', 'Subscription URL must use http:// or https://', initial) };
    }
    let currentUrl = initial;
    let redirects = 0;
    const visited = new Set<string>();
    const cookieJar: string[] = [];

    while (true) {
      const headers: Record<string, string> = { 'User-Agent': this.userAgent, ...(extraHeaders ?? {}) };
      if (cookieJar.length > 0 && !headers['Cookie']) {
        headers['Cookie'] = cookieJar.join('; ');
      }
      const req: HttpRequest = {
        url: currentUrl,
        method: 'GET',
        headers,
        body: '',
        timeoutMs: 15000,
        maxBytes: this.maxBytes
      };
      const res = await this.transport.send(req);
      if (!res.ok || !res.response) {
        return {
          ok: false,
          finalUrl: currentUrl,
          redirectCount: redirects,
          byteSize: 0,
          traffic: null,
          body: new Uint8Array(0),
          error: res.error ?? makeError('SUB_NETWORK_ERROR', 'HTTP request failed', currentUrl)
        };
      }
      const resp = res.response;
      for (const sc of resp.setCookies) {
        const kv = sc.split(';')[0].trim();
        if (kv.includes('=') && !cookieJar.includes(kv)) cookieJar.push(kv);
      }

      if (SubscriptionEngine.isRedirectStatus(resp.statusCode)) {
        const loc = headerIgnoreCase(resp.headers, 'location');
        if (!loc) {
          return { ok: false, finalUrl: currentUrl, redirectCount: redirects, byteSize: 0, traffic: null, body: new Uint8Array(0), error: makeError('SUB_REDIRECT_NO_LOCATION', 'Redirect missing Location header', `status=${resp.statusCode}`) };
        }
        const nextUrl = SubscriptionEngine.resolveRedirectUrl(currentUrl, loc);
        if (redirects >= this.maxRedirects) {
          return { ok: false, finalUrl: currentUrl, redirectCount: redirects, byteSize: 0, traffic: null, body: new Uint8Array(0), error: makeError('SUB_TOO_MANY_REDIRECTS', `Exceeded max redirects (${this.maxRedirects})`, nextUrl) };
        }
        visited.add(currentUrl);
        if (visited.has(nextUrl)) {
          return { ok: false, finalUrl: currentUrl, redirectCount: redirects, byteSize: 0, traffic: null, body: new Uint8Array(0), error: makeError('SUB_REDIRECT_LOOP', 'Detected redirect loop', nextUrl) };
        }
        redirects++;
        currentUrl = nextUrl;
        continue;
      }

      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        return { ok: false, finalUrl: currentUrl, redirectCount: redirects, byteSize: 0, traffic: null, body: new Uint8Array(0), error: makeError('SUB_HTTP_STATUS', `Subscription returned HTTP ${resp.statusCode}`, currentUrl) };
      }
      if (resp.body.length === 0) {
        return { ok: false, finalUrl: currentUrl, redirectCount: redirects, byteSize: 0, traffic: null, body: new Uint8Array(0), error: makeError('CONFIG_EMPTY', 'Subscription body is empty', currentUrl) };
      }
      if (resp.body.length > this.maxBytes) {
        return { ok: false, finalUrl: currentUrl, redirectCount: redirects, byteSize: 0, traffic: null, body: new Uint8Array(0), error: makeError('SUB_SIZE_EXCEEDED', 'Subscription exceeds 16 MiB limit', `size=${resp.body.length}`) };
      }
      const text = utf8Decode(resp.body);
      if (!ImportPayloadParser.looksLikeClashYaml(text)) {
        return { ok: false, finalUrl: currentUrl, redirectCount: redirects, byteSize: 0, traffic: null, body: new Uint8Array(0), error: makeError('CONFIG_INVALID_YAML', 'Content does not look like a Clash YAML profile', currentUrl) };
      }
      const ui = headerIgnoreCase(resp.headers, 'subscription-userinfo');
      const traffic = ui ? SubscriptionEngine.parseSubscriptionUserinfo(ui) : null;
      return {
        ok: true,
        finalUrl: currentUrl,
        redirectCount: redirects,
        byteSize: resp.body.length,
        traffic,
        body: resp.body
      };
    }
  }

  async refreshProfile(
    vault: ProfileVault,
    profileId: string,
    profileName: string,
    url: string,
    opts?: {
      sourceKind?: string;
      panelType?: string;
      expectedSourceUrl?: string;
      expectedRevision?: number;
      setAsActive?: boolean;
    }
  ): Promise<SubscriptionFetchResult> {
    const fetched = await this.fetch(url);
    if (!fetched.ok) return fetched;
    if (opts?.expectedSourceUrl !== undefined || opts?.expectedRevision !== undefined) {
      const staleErr = vault.acceptRefresh(profileId, opts.expectedSourceUrl, opts.expectedRevision);
      if (staleErr) {
        return { ok: false, finalUrl: fetched.finalUrl, redirectCount: fetched.redirectCount, byteSize: 0, traffic: null, body: new Uint8Array(0), error: staleErr };
      }
    }
    const saveRes = vault.saveProfile(profileId, profileName, fetched.body, {
      sourceUrl: url,
      sourceKind: opts?.sourceKind ?? 'subscription',
      panelType: opts?.panelType ?? '',
      updatedAtMs: Date.now(),
      traffic: fetched.traffic,
      setAsActive: opts?.setAsActive
    });
    if (!saveRes.ok) {
      return { ok: false, finalUrl: fetched.finalUrl, redirectCount: fetched.redirectCount, byteSize: 0, traffic: null, body: new Uint8Array(0), error: saveRes.error };
    }
    return fetched;
  }
}
