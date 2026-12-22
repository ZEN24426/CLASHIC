import { url } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { http } from '@kit.NetworkKit';
import type { ReadmeDiscoveryTransport } from './ReadmeDiscovery.ts';
import type { ReadmePanelResponse, ReadmePanelTransport } from './ReadmePanel.ts';
import { checkedUrl } from './SubscriptionMigration.ts';
import type { ParsedUrl, UrlParser } from './SubscriptionMigration.ts';
import { fetchConfigFromUrl, HTTP_REDIRECT_BLOCKED } from './RemoteConfigImport.ts';
import type { UrlFetchOutcome } from './RemoteConfigImport.ts';

const MAX_README_BYTES: number = 256 * 1024;

class ReadmeUrlParser implements UrlParser {
  parse(value: string, base?: string): ParsedUrl {
    return url.URL.parseURL(value, base);
  }
}

export const readmeUrlParser: UrlParser = new ReadmeUrlParser();

async function request(target: string, options: http.HttpRequestOptions): Promise<http.HttpResponse> {
  const checked = checkedUrl(target, readmeUrlParser);
  const session = http.createHttp();
  try {
    options.usingCache = false;
    options.usingProxy = false;
    options.maxRedirects = 0;
    return await session.request(checked.href, options);
  } finally {
    session.destroy();
  }
}

function responseCookies(response: http.HttpResponse): string[] {
  const headers = response.header as Record<string, Object>;
  for (const key of Object.keys(headers)) {
    if (key.toLowerCase() !== 'set-cookie') continue;
    const value = headers[key];
    if (typeof value === 'string') return value.split(/\r?\n|,(?=\s*[^\s=;,]+\s*=)/);
    if (Array.isArray(value)) return value as string[];
  }
  return [];
}

class ReadmeNetwork implements ReadmeDiscoveryTransport, ReadmePanelTransport {
  async read(target: string): Promise<string | null> {
    const response = await request(target, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 3500,
      readTimeout: 4500,
      maxLimit: MAX_README_BYTES
    });
    return response.responseCode === 200 && typeof response.result === 'string' ? response.result : null;
  }

  async probe(origin: string): Promise<boolean> {
    try {
      const response = await request(origin, {
        method: http.RequestMethod.HEAD,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 3500,
        readTimeout: 3500,
        maxLimit: 4096
      });
      return response.responseCode >= 200 && response.responseCode < 500;
    } catch (error) {
      // A site that answers with a redirect is reachable. Its redirect is never followed.
      return (error as BusinessError).code === HTTP_REDIRECT_BLOCKED;
    }
  }

  async send(target: string, method: 'GET' | 'POST', headers: Record<string, string>,
    body: string): Promise<ReadmePanelResponse> {
    const options: http.HttpRequestOptions = {
      method: method === 'GET' ? http.RequestMethod.GET : http.RequestMethod.POST,
      expectDataType: http.HttpDataType.STRING,
      header: headers,
      connectTimeout: 8000,
      readTimeout: 10000,
      maxLimit: 512 * 1024
    };
    if (method === 'POST') options.body = body;
    try {
      const response = await request(target, options);
      return {
        status: response.responseCode,
        body: typeof response.result === 'string' ? response.result : '',
        cookies: responseCookies(response)
      };
    } catch (error) {
      if ((error as BusinessError).code === HTTP_REDIRECT_BLOCKED) return { status: 302, body: '', cookies: [] };
      throw new Error('network');
    }
  }
}

export const readmeNetwork: ReadmeNetwork = new ReadmeNetwork();

/** Subscription URLs carry access tokens. Follow the same no-redirect policy as panel login. */
export async function fetchReadmeConfig(target: string): Promise<UrlFetchOutcome> {
  try {
    return await fetchConfigFromUrl(checkedUrl(target, readmeUrlParser).href, true);
  } catch (_) { return { status: 'invalid-url' }; }
}
