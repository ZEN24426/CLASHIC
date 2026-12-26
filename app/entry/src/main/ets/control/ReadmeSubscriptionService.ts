import { ProfileVault } from './ProfileVault.ts';
import { SubscriptionEngine } from './SubscriptionEngine.ts';
import {
  DEFAULT_USER_AGENT,
  MAX_PROFILE_BYTES,
  makeError,
  stripBomAndTrim,
  utf8Decode
} from './types.ts';
import type {
  ControlError,
  HttpTransport,
  TrafficInfo
} from './types.ts';

export interface ReadmeLoginResult {
  ok: boolean;
  subscriptionUrl: string;
  panelType: string;
  error?: ControlError;
}

export interface ReadmeImportResult {
  ok: boolean;
  profileId: string;
  panelType: string;
  subscriptionUrl: string;
  redirectCount: number;
  byteSize: number;
  traffic: TrafficInfo | null;
  error?: ControlError;
}

function normalizeOrigin(raw: string): string | null {
  const trimmed = stripBomAndTrim(raw);
  if (!trimmed.toLowerCase().startsWith('https://')) return null;
  const noSlash = trimmed.endsWith('/') ? trimmed.slice(0, -1) : trimmed;
  const host = noSlash.slice(8);
  if (!host || /[/?#]/.test(host)) return null;
  return noSlash;
}

function buildCookieHeader(setCookies: string[]): string {
  const pairs: string[] = [];
  for (const line of setCookies) {
    const kv = line.split(';')[0].trim();
    if (kv.includes('=')) pairs.push(kv);
  }
  return pairs.join('; ');
}

function findSsPanelLink(html: string, origin: string): string | null {
  const normalized = html.replace(/&amp;/g, '&').replace(/&#38;/g, '&').replace(/&#x26;/g, '&');
  const m = /\/link\/([^"'<>\s)]+)/.exec(normalized);
  return m ? `${origin}/link/${m[1]}` : null;
}

export class ReadmeSubscriptionService {
  private readonly transport: HttpTransport;
  private readonly subscriptionEngine: SubscriptionEngine;

  constructor(transport: HttpTransport, subscriptionEngine?: SubscriptionEngine) {
    this.transport = transport;
    this.subscriptionEngine = subscriptionEngine ?? new SubscriptionEngine(transport);
  }

  async loginAndFetchSubscriptionUrl(originRaw: string, emailRaw: string, password: string): Promise<ReadmeLoginResult> {
    const origin = normalizeOrigin(originRaw);
    if (!origin) {
      return { ok: false, subscriptionUrl: '', panelType: '', error: makeError('README_INVALID_SITE', 'Panel origin must be a valid HTTPS origin', originRaw) };
    }
    const email = stripBomAndTrim(emailRaw);
    if (!email || !email.includes('@') || !password) {
      return { ok: false, subscriptionUrl: '', panelType: '', error: makeError('README_INVALID_CREDENTIALS', 'Email or password is invalid') };
    }

    const v2 = await this.tryV2Board(origin, email, password);
    if (v2 !== null) return v2;
    return this.trySsPanel(origin, email, password);
  }

  private async tryV2Board(origin: string, email: string, password: string): Promise<ReadmeLoginResult | null> {
    const loginRes = await this.transport.send({
      url: `${origin}/api/v1/passport/auth/login`,
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'User-Agent': DEFAULT_USER_AGENT },
      body: JSON.stringify({ email, password }),
      timeoutMs: 15000,
      maxBytes: MAX_PROFILE_BYTES
    });
    if (!loginRes.ok || !loginRes.response) {
      return { ok: false, subscriptionUrl: '', panelType: '', error: loginRes.error ?? makeError('README_NETWORK_ERROR', 'V2Board login failed', origin) };
    }
    const resp = loginRes.response;
    if (resp.statusCode === 404 || resp.statusCode === 405) return null; // fallback to SSPanel

    let json: Record<string, Object | undefined> = {};
    try { json = JSON.parse(utf8Decode(resp.body)) as Record<string, Object | undefined>; } catch (_) { /* ignore */ }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      return { ok: false, subscriptionUrl: '', panelType: '', error: makeError('README_LOGIN_REJECTED', 'V2Board rejected login', String(json['message'] ?? `HTTP ${resp.statusCode}`)) };
    }
    const data = (json['data'] && typeof json['data'] === 'object') ? (json['data'] as Record<string, string | undefined>) : (json as Record<string, string | undefined>);
    const token = String(data['token'] ?? '');
    const authHeader = String(data['auth_data'] ?? '') || token;
    if (!authHeader) {
      return { ok: false, subscriptionUrl: '', panelType: '', error: makeError('README_MISSING_TOKEN', 'V2Board login returned no auth_data or token') };
    }

    const subRes = await this.transport.send({
      url: `${origin}/api/v1/user/getSubscribe`,
      method: 'GET',
      headers: { 'Authorization': authHeader, 'User-Agent': DEFAULT_USER_AGENT },
      body: '',
      timeoutMs: 15000,
      maxBytes: MAX_PROFILE_BYTES
    });
    if (!subRes.ok || !subRes.response) {
      return { ok: false, subscriptionUrl: '', panelType: 'V2Board', error: subRes.error ?? makeError('README_NETWORK_ERROR', 'V2Board getSubscribe failed', origin) };
    }
    const subResp = subRes.response;
    let subJson: Record<string, Object | undefined> = {};
    try { subJson = JSON.parse(utf8Decode(subResp.body)) as Record<string, Object | undefined>; } catch (_) { /* ignore */ }
    if (subResp.statusCode < 200 || subResp.statusCode >= 300) {
      return { ok: false, subscriptionUrl: '', panelType: 'V2Board', error: makeError('README_GET_SUBSCRIBE_FAILED', 'V2Board getSubscribe failed', String(subJson['message'] ?? `HTTP ${subResp.statusCode}`)) };
    }
    const subData = (subJson['data'] && typeof subJson['data'] === 'object') ? (subJson['data'] as Record<string, string | undefined>) : (subJson as Record<string, string | undefined>);
    const subUrl = stripBomAndTrim(String(subData['subscribe_url'] ?? ''));
    if (subUrl.startsWith('http://') || subUrl.startsWith('https://')) {
      return { ok: true, subscriptionUrl: subUrl, panelType: 'V2Board' };
    }
    if (token) {
      return { ok: true, subscriptionUrl: `${origin}/api/v1/client/subscribe?token=${encodeURIComponent(token)}`, panelType: 'V2Board' };
    }
    return { ok: false, subscriptionUrl: '', panelType: 'V2Board', error: makeError('README_UNSUPPORTED_PANEL', 'V2Board response missing subscribe_url') };
  }

  private async trySsPanel(origin: string, email: string, password: string): Promise<ReadmeLoginResult> {
    const form = `email=${encodeURIComponent(email)}&passwd=${encodeURIComponent(password)}&remember_me=on`;
    const loginRes = await this.transport.send({
      url: `${origin}/auth/login`,
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded', 'User-Agent': DEFAULT_USER_AGENT },
      body: form,
      timeoutMs: 15000,
      maxBytes: MAX_PROFILE_BYTES
    });
    if (!loginRes.ok || !loginRes.response) {
      return { ok: false, subscriptionUrl: '', panelType: '', error: loginRes.error ?? makeError('README_NETWORK_ERROR', 'SSPanel login failed', origin) };
    }
    const resp = loginRes.response;
    if (resp.statusCode === 404 || resp.statusCode === 405) {
      return { ok: false, subscriptionUrl: '', panelType: '', error: makeError('README_UNSUPPORTED_PANEL', 'Panel supports neither V2Board nor SSPanel routes', origin) };
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      return { ok: false, subscriptionUrl: '', panelType: '', error: makeError('README_LOGIN_REJECTED', 'SSPanel login rejected', `HTTP ${resp.statusCode}`) };
    }
    let json: Record<string, string | number | undefined> = {};
    try { json = JSON.parse(utf8Decode(resp.body)) as Record<string, string | number | undefined>; } catch (_) { /* ignore */ }
    if (Number(json['ret']) !== 1) {
      return { ok: false, subscriptionUrl: '', panelType: '', error: makeError('README_LOGIN_REJECTED', 'SSPanel rejected credentials', String(json['msg'] ?? `ret=${json['ret']}`)) };
    }
    const cookie = buildCookieHeader(resp.setCookies);
    if (!cookie) {
      return { ok: false, subscriptionUrl: '', panelType: '', error: makeError('README_MISSING_COOKIE', 'SSPanel login returned no Set-Cookie') };
    }
    const pageRes = await this.transport.send({
      url: `${origin}/user`,
      method: 'GET',
      headers: { 'Cookie': cookie, 'User-Agent': DEFAULT_USER_AGENT },
      body: '',
      timeoutMs: 15000,
      maxBytes: MAX_PROFILE_BYTES
    });
    if (!pageRes.ok || !pageRes.response) {
      return { ok: false, subscriptionUrl: '', panelType: 'SSPanel', error: pageRes.error ?? makeError('README_NETWORK_ERROR', 'SSPanel /user request failed', origin) };
    }
    if (pageRes.response.statusCode < 200 || pageRes.response.statusCode >= 300) {
      return { ok: false, subscriptionUrl: '', panelType: 'SSPanel', error: makeError('README_USER_PAGE_FAILED', `SSPanel /user returned HTTP ${pageRes.response.statusCode}`) };
    }
    const link = findSsPanelLink(utf8Decode(pageRes.response.body), origin);
    if (!link) {
      return { ok: false, subscriptionUrl: '', panelType: 'SSPanel', error: makeError('README_MISSING_LINK', 'No /link/ subscription URL found on SSPanel /user page') };
    }
    return { ok: true, subscriptionUrl: link, panelType: 'SSPanel' };
  }

  async loginAndImportToVault(
    vault: ProfileVault,
    profileId: string,
    profileName: string,
    originRaw: string,
    emailRaw: string,
    password: string
  ): Promise<ReadmeImportResult> {
    const login = await this.loginAndFetchSubscriptionUrl(originRaw, emailRaw, password);
    if (!login.ok) {
      return { ok: false, profileId: '', panelType: login.panelType, subscriptionUrl: '', redirectCount: 0, byteSize: 0, traffic: null, error: login.error };
    }
    const fetched = await this.subscriptionEngine.refreshProfile(vault, profileId, profileName, login.subscriptionUrl, {
      sourceKind: 'readme-subscription',
      panelType: login.panelType,
      setAsActive: true
    });
    if (!fetched.ok) {
      return { ok: false, profileId, panelType: login.panelType, subscriptionUrl: login.subscriptionUrl, redirectCount: fetched.redirectCount, byteSize: 0, traffic: null, error: fetched.error };
    }
    return {
      ok: true,
      profileId,
      panelType: login.panelType,
      subscriptionUrl: login.subscriptionUrl,
      redirectCount: fetched.redirectCount,
      byteSize: fetched.byteSize,
      traffic: fetched.traffic
    };
  }

  async refreshExisting(vault: ProfileVault, profileId: string): Promise<ReadmeImportResult> {
    const meta = vault.getMetadata(profileId);
    if (!meta) {
      return { ok: false, profileId, panelType: '', subscriptionUrl: '', redirectCount: 0, byteSize: 0, traffic: null, error: makeError('README_PROFILE_NOT_FOUND', 'Cannot refresh unknown profile', profileId) };
    }
    if (!meta.sourceUrl) {
      return { ok: false, profileId, panelType: meta.panelType, subscriptionUrl: '', redirectCount: 0, byteSize: 0, traffic: null, error: makeError('README_NO_SOURCE_URL', 'Profile has no saved subscription URL', profileId) };
    }
    const fetched = await this.subscriptionEngine.refreshProfile(vault, profileId, meta.name, meta.sourceUrl, {
      sourceKind: meta.sourceKind,
      panelType: meta.panelType,
      expectedSourceUrl: meta.sourceUrl,
      expectedRevision: meta.revision
    });
    if (!fetched.ok) {
      return { ok: false, profileId, panelType: meta.panelType, subscriptionUrl: meta.sourceUrl, redirectCount: fetched.redirectCount, byteSize: 0, traffic: null, error: fetched.error };
    }
    return {
      ok: true,
      profileId,
      panelType: meta.panelType,
      subscriptionUrl: meta.sourceUrl,
      redirectCount: fetched.redirectCount,
      byteSize: fetched.byteSize,
      traffic: fetched.traffic
    };
  }
}
