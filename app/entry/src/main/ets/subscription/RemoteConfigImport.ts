/** Remote and camera-sourced configuration import: URL download, QR scan and
 * in-memory inspection source. Downloaded or scanned bytes never bypass the
 * page's structural check and encrypted-save path; they only replace the
 * file picker as the byte source. */
import { common } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { BusinessError } from '@kit.BasicServicesKit';
import type { InspectionReader } from './ConfigInspectionWorkflow';
import { MAX_SAVED_PROFILE_BYTES } from '../vault/VaultTransaction.ts';

const MAX_IMPORT_BYTES: number = 16 * 1024 * 1024;
const FETCH_CONNECT_TIMEOUT_MS: number = 10000;
const FETCH_READ_TIMEOUT_MS: number = 20000;
const HTTP_RECEIVE_WRITE_FAILED: number = 2300023;
const HTTP_FILE_SIZE_EXCEEDED: number = 2300063;
export const HTTP_REDIRECT_BLOCKED: number = 2300047;
const SCAN_USER_CANCELLED_CODE: number = 1000500002;

export interface UrlFetchOutcome {
  status: 'fetched' | 'invalid-url' | 'too-large' | 'bad-response' | 'network-error';
  data?: Uint8Array;
  errorCode?: string;
  errorMessage?: string;
}

export interface QrScanOutcome {
  status: 'scanned' | 'cancelled' | 'unavailable';
  text?: string;
  errorCode?: number;
  errorMessage?: string;
}

/** InspectionReader over an in-memory byte array; the caller keeps ownership
 * of the array and wipes it when the save flow finishes. */
export class MemoryInspectionReader implements InspectionReader {
  private data: Uint8Array;
  private offset: number = 0;

  constructor(data: Uint8Array) { this.data = data; }

  async read(buffer: Uint8Array): Promise<number> {
    const remaining: number = this.data.length - this.offset;
    if (remaining <= 0) return 0;
    const count: number = remaining < buffer.length ? remaining : buffer.length;
    buffer.set(this.data.subarray(this.offset, this.offset + count), 0);
    this.offset += count;
    return count;
  }

  async close(): Promise<void> {}
}

export function isHttpUrlText(text: string): boolean {
  const trimmed: string = text.trim();
  return trimmed.startsWith('https://') || trimmed.startsWith('http://');
}

/** Relaxed classification matching control-cj ImportPayloadParser:
 * recognizes deep links (clash://, clashmeta://), http(s) URLs, node share URIs
 * (hy2/hysteria2/ss/trojan/vmess/vless), and Clash YAML with comments or proxy-providers. */
export function classifyImportText(text: string): 'url' | 'yaml' | 'unsupported' {
  const trimmed: string = text.replace(/^\uFEFF/, '').trim();
  const lower: string = trimmed.toLowerCase();
  if (lower.startsWith('clash://') || lower.startsWith('clashmeta://') || isHttpUrlText(trimmed)) {
    return 'url';
  }
  if (lower.startsWith('hy2://') || lower.startsWith('hysteria2://') || lower.startsWith('ss://') ||
    lower.startsWith('trojan://') || lower.startsWith('vmess://') || lower.startsWith('vless://')) {
    return 'yaml';
  }
  if (trimmed.includes('proxies:') || trimmed.includes('proxy-groups:') ||
    trimmed.includes('proxy-providers:') || trimmed.includes('mixed-port:') ||
    trimmed.includes('rule-providers:') || trimmed.includes('rules:')) {
    return 'yaml';
  }
  return 'unsupported';
}

export function textToConfigBytes(text: string): Uint8Array {
  return new util.TextEncoder().encodeInto(text);
}

/** Downloads a subscription or configuration URL over http(s). The request
 * announces a Clash-family user agent so subscription backends return YAML,
 * and limits the response before handing the bytes to the importer. */
export async function fetchConfigFromUrl(url: string, httpsWithoutRedirects: boolean = false): Promise<UrlFetchOutcome> {
  const target: string = url.trim();
  if (httpsWithoutRedirects ? !target.startsWith('https://') : !isHttpUrlText(target)) return { status: 'invalid-url' };
  let session: http.HttpRequest | undefined;
  try {
    session = http.createHttp();
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      header: { 'User-Agent': 'clash.meta' },
      connectTimeout: FETCH_CONNECT_TIMEOUT_MS,
      readTimeout: FETCH_READ_TIMEOUT_MS,
      maxLimit: MAX_IMPORT_BYTES + 1,
      usingCache: false
    };
    const response: http.HttpResponse = await session.request(target, options);
    const body = response.result;
    if (!(body instanceof ArrayBuffer)) return { status: 'bad-response', errorMessage: '响应体不是二进制数据' };
    // This is a full GET. In particular a 206 fragment can still pass the
    // YAML check and must never replace the saved profile.
    if (response.responseCode !== 200) {
      new Uint8Array(body).fill(0);
      return { status: 'bad-response', errorCode: `HTTP_${response.responseCode}`, errorMessage: `HTTP ${response.responseCode}` };
    }
    if (body.byteLength === 0) return { status: 'bad-response', errorMessage: '订阅响应为空' };
    if (body.byteLength > MAX_IMPORT_BYTES) {
      new Uint8Array(body).fill(0);
      return { status: 'too-large', errorMessage: `订阅体积超过 16 MiB (${body.byteLength} bytes)` };
    }
    return { status: 'fetched', data: new Uint8Array(body) };
  } catch (error) {
    const err = error as BusinessError;
    const code: number = err.code;
    if (code === HTTP_RECEIVE_WRITE_FAILED || code === HTTP_FILE_SIZE_EXCEEDED) {
      return { status: 'too-large', errorCode: `HTTP_${code}`, errorMessage: err.message || '订阅体积超过限制' };
    }
    return { status: 'network-error', errorCode: `HTTP_${code ?? 'UNKNOWN'}`, errorMessage: err.message || '网络请求失败' };
  } finally {
    session?.destroy();
  }
}

/** Opens the system scan page (camera and album) and returns the recognized
 * text or exact BusinessError code/message without swallowing errors. */
export async function scanConfigQr(context: common.Context): Promise<QrScanOutcome> {
  const options: scanBarcode.ScanOptions = {
    scanTypes: [scanCore.ScanType.ALL],
    enableMultiMode: false,
    enableAlbum: true
  };
  try {
    const result: scanBarcode.ScanResult = await scanBarcode.startScanForResult(context, options);
    const value: string = result.originalValue;
    if (value.length === 0) return { status: 'cancelled' };
    return { status: 'scanned', text: value };
  } catch (error) {
    const err = error as BusinessError;
    if (err.code === SCAN_USER_CANCELLED_CODE) return { status: 'cancelled' };
    return {
      status: 'unavailable',
      errorCode: err.code,
      errorMessage: err.message || '二维码扫描异常'
    };
  }
}
