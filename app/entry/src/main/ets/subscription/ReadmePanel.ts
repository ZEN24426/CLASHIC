import { checkedUrl } from './SubscriptionMigration.ts';
import type { ParsedUrl, UrlParser } from './SubscriptionMigration.ts';

export interface ReadmePanelResponse {
  status: number;
  body: string;
  cookies: string[];
}

export interface ReadmePanelTransport {
  /** Send one HTTPS request with redirects and ambient credentials disabled. */
  send(url: string, method: 'GET' | 'POST', headers: Record<string, string>, body: string): Promise<ReadmePanelResponse>;
}

export interface ReadmeSubscription {
  url: string;
  host: string;
  panel: string;
}

export type ReadmePanelErrorCode = 'invalid-site' | 'invalid-credentials' | 'rejected' | 'unsupported' | 'network' | 'cancelled';

export class ReadmePanelError extends Error {
  constructor(code: ReadmePanelErrorCode) {
    super(code);
    this.name = 'ReadmePanelError';
  }
}

interface PanelData {
  token?: string;
  auth_data?: string;
  subscribe_url?: string;
}

interface PanelReply {
  data?: string | PanelData;
  message?: string;
  success?: boolean;
  status?: string;
  error?: Object | null;
  ret?: number;
}

const MAX_RESPONSE_CHARS = 256 * 1024;
const MAX_HEADER_CHARS = 4096;
const MAX_URL_CHARS = 4096;

function requireCurrent(isCurrent?: () => boolean): void {
  try {
    if (isCurrent === undefined || isCurrent()) return;
  } catch (_) {
    // A caller that can no longer verify the current request cannot send it.
  }
  throw new ReadmePanelError('cancelled');
}

function selectedOrigin(value: string, parser: UrlParser): string {
  let site: ParsedUrl;
  try {
    site = checkedUrl(value, parser);
  } catch (_) {
    throw new ReadmePanelError('invalid-site');
  }
  if (!/^https:\/\/[^/?#]+\/?$/i.test(value) || site.href !== site.origin + '/' || site.search !== '') {
    throw new ReadmePanelError('invalid-site');
  }
  return site.origin;
}

async function sendPanel(transport: ReadmePanelTransport, origin: string, path: string,
  method: 'GET' | 'POST', headers: Record<string, string>, body: string,
  isCurrent?: () => boolean): Promise<ReadmePanelResponse> {
  requireCurrent(isCurrent);
  let response: ReadmePanelResponse;
  try {
    response = await transport.send(origin + path, method, headers, body);
  } catch (_) {
    requireCurrent(isCurrent);
    throw new ReadmePanelError('network');
  }
  requireCurrent(isCurrent);
  if (!response || !Number.isInteger(response.status) || response.status < 100 || response.status > 599 ||
      typeof response.body !== 'string' || response.body.length > MAX_RESPONSE_CHARS) {
    throw new ReadmePanelError('network');
  }
  if (response.status >= 300 && response.status < 400) throw new ReadmePanelError('rejected');
  return response;
}

function parseReply(body: string): PanelReply | undefined {
  try {
    const value = JSON.parse(body) as PanelReply;
    if (value === null || typeof value !== 'object' || Array.isArray(value)) return undefined;
    return value;
  } catch (_) {
    return undefined;
  }
}

function requireSuccess(response: ReadmePanelResponse): void {
  if (response.status >= 200 && response.status < 300) return;
  if (response.status >= 500) throw new ReadmePanelError('network');
  throw new ReadmePanelError('rejected');
}

function hasExplicitError(value: PanelReply): boolean {
  return value.success === false || (value.error !== undefined && value.error !== null);
}

function replyRejected(value: PanelReply): boolean {
  if (hasExplicitError(value)) return true;
  // Xboard includes a display message even on success. Require its complete
  // success marker before treating that message as informational.
  if (value.status !== undefined) return value.status !== 'success' || value.error !== null;
  return typeof value.message === 'string' && value.message.length > 0;
}

function safeAuthorization(value: string): boolean {
  return value.length > 0 && value.length <= MAX_HEADER_CHARS && value === value.trim() &&
    /^[\x20-\x7e]+$/.test(value);
}

function previewSubscription(value: string, parser: UrlParser, panel: string): ReadmeSubscription {
  if (value.length > MAX_URL_CHARS || !/^https:\/\//i.test(value)) throw new ReadmePanelError('rejected');
  try {
    const parsed = checkedUrl(value, parser);
    if (parsed.href === parsed.origin + '/' || parsed.href.length > MAX_URL_CHARS) {
      throw new ReadmePanelError('rejected');
    }
    return { url: parsed.href, host: parsed.origin.slice('https://'.length), panel };
  } catch (_) {
    throw new ReadmePanelError('rejected');
  }
}

async function tryV2Board(origin: string, email: string, password: string, parser: UrlParser,
  transport: ReadmePanelTransport, isCurrent?: () => boolean): Promise<ReadmeSubscription | undefined> {
  const login = await sendPanel(transport, origin, '/api/v1/passport/auth/login', 'POST',
    { 'Content-Type': 'application/json' }, JSON.stringify({ email, password }), isCurrent);
  const envelope = parseReply(login.body);
  if (login.status === 404 || login.status === 405) {
    // An absent route can fall back. A structured panel refusal is terminal.
    if (envelope !== undefined && (envelope.status !== undefined || hasExplicitError(envelope) ||
        (envelope.message && !/^(not found|method not allowed)\.?$/i.test(envelope.message)))) {
      throw new ReadmePanelError('rejected');
    }
    return undefined;
  }
  requireSuccess(login);
  if (envelope === undefined) throw new ReadmePanelError('unsupported');
  if (replyRejected(envelope)) throw new ReadmePanelError('rejected');
  const loginData = envelope.data;
  let token = typeof loginData === 'string' ? loginData : '';
  let authorization = '';
  if (loginData !== undefined && loginData !== null && typeof loginData === 'object' && !Array.isArray(loginData)) {
    if (typeof loginData.token === 'string') token = loginData.token;
    if (typeof loginData.auth_data === 'string') authorization = loginData.auth_data;
  }
  if (authorization === '') authorization = token;
  if (!safeAuthorization(authorization)) throw new ReadmePanelError('rejected');

  const response = await sendPanel(transport, origin, '/api/v1/user/getSubscribe', 'GET',
    { 'Authorization': authorization }, '', isCurrent);
  requireSuccess(response);
  const subscription = parseReply(response.body);
  if (subscription === undefined || replyRejected(subscription)) throw new ReadmePanelError('rejected');
  const data = subscription.data;
  if (data !== undefined && data !== null && typeof data === 'object' && !Array.isArray(data) &&
      data.subscribe_url !== undefined && data.subscribe_url !== '') {
    if (typeof data.subscribe_url !== 'string') throw new ReadmePanelError('rejected');
    return previewSubscription(data.subscribe_url, parser, 'V2Board');
  }
  if (token.length === 0 || token.length > MAX_HEADER_CHARS || !/^[\x21-\x7e]+$/.test(token)) {
    throw new ReadmePanelError('unsupported');
  }
  return previewSubscription(origin + '/api/v1/client/subscribe?token=' + encodeURIComponent(token), parser, 'V2Board');
}

function cookieHeader(cookies: string[]): string {
  if (!Array.isArray(cookies) || cookies.length > 32) return '';
  const pairs: string[] = [];
  for (const line of cookies) {
    if (typeof line !== 'string' || line.length > MAX_HEADER_CHARS || /[\u0000-\u001f\u007f]/.test(line)) continue;
    const pair = line.split(';')[0].trim();
    if (/^[!#$%&'*+.^_\x60|~0-9A-Za-z-]+=[\x21\x23-\x2b\x2d-\x3a\x3c-\x5b\x5d-\x7e]*$/.test(pair)) {
      pairs.push(pair);
    }
  }
  const value = pairs.join('; ');
  return value.length <= MAX_HEADER_CHARS ? value : '';
}

function findSsPanelSubscription(body: string, origin: string, parser: UrlParser): ReadmeSubscription {
  const candidates = /(?:^|[\s"'=<>()])((?:(?:https:)?\/\/[^\/\s<>"']+)?\/link\/[a-z0-9_-]+(?:\?[^<>"'\s)]*)?)(?=$|[\s"'<>)])/gi;
  let match: RegExpExecArray | null;
  while ((match = candidates.exec(body)) !== null) {
    // Links in the panel's HTML can escape query separators. Decode them once
    // before validating the full URL and its origin.
    const value = match[1].replace(/&(?:amp|#0*38|#x0*26);/gi, '&');
    if (value.length > MAX_URL_CHARS) continue;
    try {
      const link = checkedUrl(value, parser, origin + '/');
      if (link.origin === origin && /^\/link\/[a-z0-9_-]+(?:\?[^#]*)?$/i.test(link.href.slice(origin.length))) {
        return previewSubscription(link.href, parser, 'SSPanel');
      }
    } catch (_) {
      // Skip links that do not meet the selected-origin contract.
    }
  }
  throw new ReadmePanelError('unsupported');
}

async function requestSsPanel(origin: string, email: string, password: string, parser: UrlParser,
  transport: ReadmePanelTransport, isCurrent?: () => boolean): Promise<ReadmeSubscription> {
  const fields = 'email=' + encodeURIComponent(email) + '&passwd=' + encodeURIComponent(password) + '&remember_me=on';
  const login = await sendPanel(transport, origin, '/auth/login', 'POST',
    { 'Content-Type': 'application/x-www-form-urlencoded' }, fields, isCurrent);
  if (login.status === 404 || login.status === 405) throw new ReadmePanelError('unsupported');
  requireSuccess(login);
  const envelope = parseReply(login.body);
  if (envelope === undefined || typeof envelope.ret !== 'number') throw new ReadmePanelError('unsupported');
  if (envelope.ret !== 1) throw new ReadmePanelError('rejected');
  const cookie = cookieHeader(login.cookies);
  if (!cookie) throw new ReadmePanelError('rejected');
  const page = await sendPanel(transport, origin, '/user', 'GET', { 'Cookie': cookie }, '', isCurrent);
  requireSuccess(page);
  return findSsPanelSubscription(page.body, origin, parser);
}

export async function requestReadmeSubscription(origin: string, email: string, password: string, parser: UrlParser,
  transport: ReadmePanelTransport, isCurrent?: () => boolean): Promise<ReadmeSubscription> {
  requireCurrent(isCurrent);
  const site = selectedOrigin(origin, parser);
  const account = email.trim();
  if (account.length > 320 || !/^[^\s@\u0000-\u001f\u007f]+@[^\s@\u0000-\u001f\u007f]+$/.test(account) ||
      password.length === 0 || password.length > 1024 || password.includes('\u0000')) {
    throw new ReadmePanelError('invalid-credentials');
  }
  // Form encoding rejects unpaired surrogates. Check before sending credentials to either panel.
  try {
    encodeURIComponent(account);
    encodeURIComponent(password);
  } catch (_) {
    throw new ReadmePanelError('invalid-credentials');
  }
  const result = await tryV2Board(site, account, password, parser, transport, isCurrent);
  if (result !== undefined) return result;
  return await requestSsPanel(site, account, password, parser, transport, isCurrent);
}
