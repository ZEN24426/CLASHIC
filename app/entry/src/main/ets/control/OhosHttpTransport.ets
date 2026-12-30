import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { DEFAULT_MAX_REDIRECTS, MAX_PROFILE_BYTES, makeError } from './types';
import type { HttpRequest, HttpTransport, HttpTransportResult } from './types';

function extractSetCookies(rawHeaders: Record<string, Object> | undefined, cookiesField: string | undefined): string[] {
  const out: string[] = [];
  if (rawHeaders) {
    for (const k of Object.keys(rawHeaders)) {
      if (k.toLowerCase() !== 'set-cookie') continue;
      const v = rawHeaders[k];
      if (Array.isArray(v)) {
        const arr = v as Object[];
        for (let i = 0; i < arr.length; i++) out.push(String(arr[i]));
      } else if (typeof v === 'string') {
        for (const line of v.split(/\r?\n/)) {
          const t = line.trim();
          if (t) out.push(t);
        }
      }
    }
  }
  if (out.length === 0 && cookiesField && cookiesField.trim().length > 0) {
    for (const line of cookiesField.split(/\r?\n/)) {
      const t = line.trim();
      if (t) out.push(t);
    }
  }
  return out;
}

/**
 * Native HarmonyOS @kit.NetworkKit single-hop HTTP transport (16 MiB, preserves
 * raw 3xx status, Location, Set-Cookie, and subscription-userinfo headers so
 * SubscriptionEngine & ReadmeSubscriptionService handle all redirect/cookie rules).
 */
export class OhosHttpTransport implements HttpTransport {
  async send(req: HttpRequest): Promise<HttpTransportResult> {
    const session = http.createHttp();
    try {
      const methodMap: Record<string, http.RequestMethod> = {
        'GET': http.RequestMethod.GET,
        'POST': http.RequestMethod.POST,
        'PUT': http.RequestMethod.PUT,
        'PATCH': http.RequestMethod.PATCH,
        'DELETE': http.RequestMethod.DELETE,
        'HEAD': http.RequestMethod.HEAD
      };
      const limit = req.maxBytes > 0 && req.maxBytes <= MAX_PROFILE_BYTES ? req.maxBytes : MAX_PROFILE_BYTES;
      const timeout = req.timeoutMs > 0 ? req.timeoutMs : 15000;
      const options: http.HttpRequestOptions = {
        method: methodMap[req.method] ?? http.RequestMethod.GET,
        header: req.headers,
        extraData: req.body.length > 0 ? req.body : undefined,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: timeout,
        readTimeout: timeout,
        maxLimit: limit,
        usingCache: false,
        // HarmonyOS @kit.NetworkKit throws BusinessError 2300047 on 301/302 when
        // maxRedirects is 0 (@ohos.net.http.d.ts:392-395). Allow up to 5 hops
        // for GET so subscription redirects work natively without failing.
        maxRedirects: req.method === 'GET' ? DEFAULT_MAX_REDIRECTS : 0
      };
      const resp = await session.request(req.url, options);
      const rawHeaders = resp.header as Record<string, Object> | undefined;
      const headers: Record<string, string> = {};
      if (rawHeaders) {
        for (const k of Object.keys(rawHeaders)) {
          const v = rawHeaders[k];
          headers[k.toLowerCase()] = Array.isArray(v) ? v.join('\n') : String(v);
        }
      }
      const setCookies = extractSetCookies(rawHeaders, resp.cookies);
      let body: Uint8Array;
      if (resp.result instanceof ArrayBuffer) {
        body = new Uint8Array(resp.result);
      } else if (typeof resp.result === 'string') {
        const bytes: number[] = [];
        for (let i = 0; i < resp.result.length; i++) bytes.push(resp.result.charCodeAt(i) & 0xff);
        body = new Uint8Array(bytes);
      } else {
        body = new Uint8Array(0);
      }
      return {
        ok: true,
        response: { statusCode: resp.responseCode, headers, setCookies, body }
      };
    } catch (err) {
      const e = err as BusinessError;
      return {
        ok: false,
        error: makeError(`OHOS_HTTP_${e.code ?? 'ERR'}`, e.message || 'Network request failed', req.url)
      };
    } finally {
      session.destroy();
    }
  }
}
