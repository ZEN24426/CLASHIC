import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { MAX_SAVED_PROFILE_BYTES } from '../vault/VaultTransaction';
import type { TrafficInfo } from './ProfileModel';
import { TrafficInfoParser } from './TrafficInfoParser';

const CONNECT_TIMEOUT_MS: number = 10000;
const READ_TIMEOUT_MS: number = 20000;
const HTTP_REDIRECT_BLOCKED: number = 2300047;
const HTTP_RECEIVE_WRITE_FAILED: number = 2300023;
const HTTP_FILE_SIZE_EXCEEDED: number = 2300063;
const TRAFFIC_HEADER: string = 'subscription-userinfo';

export interface SubscriptionDownloadResult {
  status: 'fetched' | 'invalid-url' | 'too-large' | 'bad-response' | 'network-error';
  data?: Uint8Array;
  traffic?: TrafficInfo;
  name?: string;
}

function headerValue(headers: Record<string, Object> | undefined, name: string): string | undefined {
  if (headers === undefined) return undefined;
  const target = name.toLowerCase();
  for (const key of Object.keys(headers)) {
    if (key.toLowerCase() !== target) continue;
    const value = headers[key];
    if (typeof value === 'string') return value;
    if (Array.isArray(value) && value.length > 0 && typeof value[0] === 'string') return value[0];
    return undefined;
  }
  return undefined;
}

/** A subscription server names the profile through Content-Disposition. Strip
 * everything a display name must never carry: path fragments, control
 * characters and oversized values. Returns undefined when no usable name. */
function sanitizeProfileName(raw: string): string | undefined {
  let name: string = raw.trim();
  const slash: number = Math.max(name.lastIndexOf('/'), name.lastIndexOf('\\'));
  if (slash >= 0) name = name.slice(slash + 1).trim();
  name = name.replace(/[\r\n\t\u0000-\u001f]/g, '');
  if (name.length === 0) return undefined;
  if (name.length > 64) name = name.slice(0, 64);
  return name;
}

function fileNameFromDisposition(value: string | undefined): string | undefined {
  if (value === undefined || value.length === 0) return undefined;
  const extended: RegExpMatchArray | null = /filename\*=(?:UTF-8|utf-8)''([^;]+)/.exec(value);
  if (extended !== null && extended[1].length > 0) {
    try { return sanitizeProfileName(decodeURIComponent(extended[1])); } catch (_) { /* fall back */ }
  }
  const quoted: RegExpMatchArray | null = /filename="([^"]+)"/.exec(value);
  if (quoted !== null && quoted[1].length > 0) return sanitizeProfileName(quoted[1]);
  const plain: RegExpMatchArray | null = /filename=([^;]+)/.exec(value);
  if (plain !== null && plain[1].length > 0) return sanitizeProfileName(plain[1]);
  return undefined;
}

export class SubscriptionDownloader {
  private readonly parser: TrafficInfoParser;
  constructor(parser: TrafficInfoParser) { this.parser = parser; }

  async download(url: string, httpsOnly: boolean): Promise<SubscriptionDownloadResult> {
    const target: string = url.trim();
    if (httpsOnly ? !target.startsWith('https://') : !(target.startsWith('https://') || target.startsWith('http://'))) {
      return { status: 'invalid-url' };
    }
    let session: http.HttpRequest | undefined;
    try {
      session = http.createHttp();
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        header: { 'User-Agent': 'clash.meta' },
        connectTimeout: CONNECT_TIMEOUT_MS,
        readTimeout: READ_TIMEOUT_MS,
        maxLimit: MAX_SAVED_PROFILE_BYTES + 1,
        usingCache: false,
        maxRedirects: 0,
        usingProxy: false
      };
      const response: http.HttpResponse = await session.request(target, options);
      const body = response.result;
      if (!(body instanceof ArrayBuffer)) return { status: 'bad-response' };
      if (response.responseCode !== 200) {
        new Uint8Array(body).fill(0);
        return { status: 'bad-response' };
      }
      if (body.byteLength === 0) return { status: 'bad-response' };
      if (body.byteLength > MAX_SAVED_PROFILE_BYTES) {
        new Uint8Array(body).fill(0);
        return { status: 'too-large' };
      }
      const data = new Uint8Array(body);
      const headers = response.header as Record<string, Object> | undefined;
      const traffic = this.parser.parse(headerValue(headers, TRAFFIC_HEADER));
      const name = fileNameFromDisposition(headerValue(headers, 'content-disposition'));
      return { status: 'fetched', data, traffic, name };
    } catch (error) {
      const code: number = (error as BusinessError).code;
      if (code === HTTP_REDIRECT_BLOCKED) return { status: 'bad-response' };
      if (code === HTTP_RECEIVE_WRITE_FAILED || code === HTTP_FILE_SIZE_EXCEEDED) return { status: 'too-large' };
      return { status: 'network-error' };
    } finally {
      session?.destroy();
    }
  }
}
