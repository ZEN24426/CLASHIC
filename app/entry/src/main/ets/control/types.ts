export type ControlVpnState =
  | 'Idle'
  | 'PreparingVpn'
  | 'TunReady'
  | 'CoreStarting'
  | 'Running'
  | 'Switching'
  | 'Stopping'
  | 'Error';

export interface ControlError {
  code: string;
  message: string;
  detail: string;
}

export interface TrafficInfo {
  upload: number;
  download: number;
  total: number;
  expire: number;
}

export interface ProfileMetadata {
  id: string;
  name: string;
  sourceUrl: string;
  sourceKind: string;
  panelType: string;
  updatedAtMs: number;
  revision: number;
  byteSize: number;
  traffic: TrafficInfo | null;
}

export interface HttpRequest {
  url: string;
  method: 'GET' | 'POST' | 'PUT' | 'DELETE' | 'HEAD';
  headers: Record<string, string>;
  body: string;
  timeoutMs: number;
  maxBytes: number;
}

export interface HttpResponse {
  statusCode: number;
  headers: Record<string, string>;
  setCookies: string[];
  body: Uint8Array;
}

export interface HttpTransportResult {
  ok: boolean;
  response?: HttpResponse;
  error?: ControlError;
}

export interface HttpTransport {
  send(req: HttpRequest): Promise<HttpTransportResult>;
}

export interface CorePaths {
  activeConfigPath: string;
  coreHomeDir: string;
  vaultDir: string;
}

export interface StorageBackend {
  writeAtomic(key: string, data: Uint8Array): ControlError | null;
  read(key: string): Uint8Array | null;
  delete(key: string): ControlError | null;
  listKeys(prefix: string): string[];
  contains(key: string): boolean;
  writeActiveCoreConfig?(data: Uint8Array): ControlError | null;
  getCorePaths?(): CorePaths;
}

export const MAX_PROFILE_BYTES: number = 16 * 1024 * 1024;
export const DEFAULT_MAX_REDIRECTS: number = 5;
export const DEFAULT_USER_AGENT: string = 'clash.meta/v1.18.0';

export function makeError(code: string, message: string, detail: string = ''): ControlError {
  return { code, message, detail };
}

export function formatError(err: ControlError | null | undefined): string {
  if (!err) {
    return '';
  }
  return err.detail && err.detail.length > 0
    ? `[${err.code}] ${err.message} (${err.detail})`
    : `[${err.code}] ${err.message}`;
}

export function stripBomAndTrim(text: string): string {
  return text.replace(/^\uFEFF/, '').trim();
}

export function utf8Encode(text: string): Uint8Array {
  const out: number[] = [];
  for (let i = 0; i < text.length; i++) {
    let cp = text.charCodeAt(i);
    if (cp >= 0xd800 && cp <= 0xdbff && i + 1 < text.length) {
      const next = text.charCodeAt(i + 1);
      if (next >= 0xdc00 && next <= 0xdfff) {
        cp = 0x10000 + ((cp - 0xd800) << 10) + (next - 0xdc00);
        i++;
      }
    }
    if (cp < 0x80) {
      out.push(cp);
    } else if (cp < 0x800) {
      out.push(0xc0 | (cp >> 6), 0x80 | (cp & 0x3f));
    } else if (cp < 0x10000) {
      out.push(0xe0 | (cp >> 12), 0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f));
    } else {
      out.push(
        0xf0 | (cp >> 18),
        0x80 | ((cp >> 12) & 0x3f),
        0x80 | ((cp >> 6) & 0x3f),
        0x80 | (cp & 0x3f)
      );
    }
  }
  return new Uint8Array(out);
}

export function utf8Decode(bytes: Uint8Array): string {
  let out = '';
  let i = 0;
  while (i < bytes.length) {
    const b0 = bytes[i];
    if (b0 < 0x80) {
      out += String.fromCharCode(b0);
      i++;
    } else if ((b0 & 0xe0) === 0xc0 && i + 1 < bytes.length) {
      const cp = ((b0 & 0x1f) << 6) | (bytes[i + 1] & 0x3f);
      out += String.fromCharCode(cp);
      i += 2;
    } else if ((b0 & 0xf0) === 0xe0 && i + 2 < bytes.length) {
      const cp = ((b0 & 0x0f) << 12) | ((bytes[i + 1] & 0x3f) << 6) | (bytes[i + 2] & 0x3f);
      out += String.fromCharCode(cp);
      i += 3;
    } else if ((b0 & 0xf8) === 0xf0 && i + 3 < bytes.length) {
      let cp =
        ((b0 & 0x07) << 18) |
        ((bytes[i + 1] & 0x3f) << 12) |
        ((bytes[i + 2] & 0x3f) << 6) |
        (bytes[i + 3] & 0x3f);
      cp -= 0x10000;
      out += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 0x3ff));
      i += 4;
    } else {
      i++;
    }
  }
  return out;
}
