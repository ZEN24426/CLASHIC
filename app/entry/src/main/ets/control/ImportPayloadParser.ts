import { makeError, stripBomAndTrim, utf8Decode } from './types.ts';
import type { ControlError } from './types.ts';

export type ImportPayloadKind = 'RemoteSubscription' | 'NodeShareYaml' | 'PlainYaml';

export interface ImportPayloadResult {
  ok: boolean;
  kind?: ImportPayloadKind;
  sourceLabel: string;
  subscriptionUrl: string;
  yamlContent: string;
  nodeCount: number;
  decodedFromBase64: boolean;
  error?: ControlError;
}

const NODE_SCHEMES = ['hy2://', 'hysteria2://', 'ss://', 'trojan://', 'vmess://', 'vless://', 'tuic://'];

function escapeYaml(value: string): string {
  return `"${value.replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/[\r\n]/g, '')}"`;
}

function preview(text: string): string {
  return text.slice(0, 48);
}

function isRemoteHttpUrl(text: string): boolean {
  const lower = text.toLowerCase();
  if (!lower.startsWith('http://') && !lower.startsWith('https://')) return false;
  if (/\s/.test(text)) return false;
  return text.length > (lower.startsWith('https://') ? 8 : 7);
}

function isNodeUri(line: string): boolean {
  const lower = line.toLowerCase();
  return NODE_SCHEMES.some((s) => lower.startsWith(s));
}

function safeDecodeComponent(value: string): string {
  try { return decodeURIComponent(value); } catch (_) { return value; }
}

function parseQuery(query: string): Map<string, string> {
  const map = new Map<string, string>();
  if (!query) return map;
  for (const pair of query.split('&')) {
    const eq = pair.indexOf('=');
    if (eq > 0) {
      map.set(pair.slice(0, eq).toLowerCase(), safeDecodeComponent(pair.slice(eq + 1)));
    }
  }
  return map;
}

function splitHostPort(raw: string): { host: string; port: number } | null {
  const t = raw.trim();
  let host = '';
  let portStr = '';
  if (t.startsWith('[')) {
    const close = t.indexOf(']');
    if (close < 0) return null;
    host = t.slice(1, close);
    const rest = t.slice(close + 1);
    if (!rest.startsWith(':')) return null;
    portStr = rest.slice(1);
  } else {
    const colon = t.lastIndexOf(':');
    if (colon < 0) return null;
    host = t.slice(0, colon);
    portStr = t.slice(colon + 1);
  }
  if (!host || !/^\d+$/.test(portStr)) return null;
  const port = parseInt(portStr, 10);
  if (port <= 0 || port > 65535) return null;
  return { host, port };
}

function splitMainQueryFrag(rest: string): { main: string; query: Map<string, string>; frag: string } {
  let withoutFrag = rest;
  let frag = '';
  const hash = rest.indexOf('#');
  if (hash >= 0) {
    withoutFrag = rest.slice(0, hash);
    frag = safeDecodeComponent(rest.slice(hash + 1));
  }
  let main = withoutFrag;
  let queryStr = '';
  const q = withoutFrag.indexOf('?');
  if (q >= 0) {
    main = withoutFrag.slice(0, q);
    queryStr = withoutFrag.slice(q + 1);
  }
  return { main, query: parseQuery(queryStr), frag };
}

function b64CharVal(c: number): number {
  if (c >= 65 && c <= 90) return c - 65;
  if (c >= 97 && c <= 122) return c - 97 + 26;
  if (c >= 48 && c <= 57) return c - 48 + 52;
  if (c === 43 || c === 45) return 62;
  if (c === 47 || c === 95) return 63;
  return -1;
}

export function tryDecodeBase64(input: string): string | null {
  const raw = stripBomAndTrim(input);
  if (raw.length < 4) return null;
  const vals: number[] = [];
  let pad = 0;
  let seenPad = false;
  for (let i = 0; i < raw.length; i++) {
    const ch = raw.charCodeAt(i);
    if (ch === 32 || ch === 10 || ch === 13 || ch === 9) continue;
    if (ch === 61) {
      seenPad = true;
      pad++;
      if (pad > 2) return null;
      continue;
    }
    if (seenPad) return null;
    const v = b64CharVal(ch);
    if (v < 0) return null;
    vals.push(v);
  }
  if (vals.length === 0 || vals.length % 4 === 1) return null;
  const out: number[] = [];
  for (let i = 0; i < vals.length; i += 4) {
    out.push(((vals[i] << 2) | (vals[i + 1] >> 4)) & 0xff);
    if (i + 2 < vals.length) {
      out.push((((vals[i + 1] & 0x0f) << 4) | (vals[i + 2] >> 2)) & 0xff);
      if (i + 3 < vals.length) {
        out.push((((vals[i + 2] & 0x03) << 6) | vals[i + 3]) & 0xff);
      }
    }
  }
  if (out.length === 0) return null;
  try { return utf8Decode(new Uint8Array(out)); } catch (_) { return null; }
}

function parseNodeToYaml(uri: string, index: number): { name: string; block: string } | null {
  const lower = uri.toLowerCase();
  const schemeEnd = uri.indexOf('://');
  if (schemeEnd < 0) return null;
  const body = uri.slice(schemeEnd + 3);
  const { main, query, frag } = splitMainQueryFrag(body);

  if (lower.startsWith('hy2://') || lower.startsWith('hysteria2://')) {
    const at = main.lastIndexOf('@');
    if (at < 0) return null;
    const password = safeDecodeComponent(main.slice(0, at));
    const hostPart = main.slice(at + 1).split('/')[0];
    const hp = splitHostPort(hostPart);
    if (!hp) return null;
    const name = frag || `hy2-${hp.host}-${index}`;
    const sni = query.get('sni') ?? hp.host;
    const insecure = (query.get('insecure') ?? '0').toLowerCase();
    const skip = insecure === '1' || insecure === 'true' ? 'true' : 'false';
    return {
      name,
      block: `  - name: ${escapeYaml(name)}\n    type: hysteria2\n    server: ${escapeYaml(hp.host)}\n    port: ${hp.port}\n    password: ${escapeYaml(password)}\n    sni: ${escapeYaml(sni)}\n    skip-cert-verify: ${skip}`
    };
  }

  if (lower.startsWith('trojan://')) {
    const at = main.lastIndexOf('@');
    if (at < 0) return null;
    const password = safeDecodeComponent(main.slice(0, at));
    const hostPart = main.slice(at + 1).split('/')[0];
    const hp = splitHostPort(hostPart);
    if (!hp) return null;
    const name = frag || `trojan-${hp.host}-${index}`;
    const sni = query.get('sni') ?? hp.host;
    const allow = (query.get('allowinsecure') ?? '0').toLowerCase();
    const skip = allow === '1' || allow === 'true' ? 'true' : 'false';
    return {
      name,
      block: `  - name: ${escapeYaml(name)}\n    type: trojan\n    server: ${escapeYaml(hp.host)}\n    port: ${hp.port}\n    password: ${escapeYaml(password)}\n    sni: ${escapeYaml(sni)}\n    skip-cert-verify: ${skip}`
    };
  }

  if (lower.startsWith('vless://')) {
    const at = main.lastIndexOf('@');
    if (at < 0) return null;
    const uuid = safeDecodeComponent(main.slice(0, at));
    const hostPart = main.slice(at + 1).split('/')[0];
    const hp = splitHostPort(hostPart);
    if (!hp) return null;
    const name = frag || `vless-${hp.host}-${index}`;
    const sec = (query.get('security') ?? '').toLowerCase();
    const tls = sec === 'tls' || sec === 'reality' ? 'true' : 'false';
    const sni = query.get('sni') ?? hp.host;
    const network = (query.get('type') ?? 'tcp').toLowerCase();
    const flow = query.get('flow') ?? '';
    let block = `  - name: ${escapeYaml(name)}\n    type: vless\n    server: ${escapeYaml(hp.host)}\n    port: ${hp.port}\n    uuid: ${escapeYaml(uuid)}\n    tls: ${tls}\n    servername: ${escapeYaml(sni)}\n    network: ${escapeYaml(network)}`;
    if (flow) block += `\n    flow: ${escapeYaml(flow)}`;
    return { name, block };
  }

  if (lower.startsWith('tuic://')) {
    const at = main.lastIndexOf('@');
    if (at < 0) return null;
    const auth = safeDecodeComponent(main.slice(0, at));
    const colon = auth.indexOf(':');
    if (colon < 0) return null;
    const uuid = auth.slice(0, colon);
    const password = auth.slice(colon + 1);
    const hostPart = main.slice(at + 1).split('/')[0];
    const hp = splitHostPort(hostPart);
    if (!hp) return null;
    const name = frag || `tuic-${hp.host}-${index}`;
    const sni = query.get('sni') ?? hp.host;
    return {
      name,
      block: `  - name: ${escapeYaml(name)}\n    type: tuic\n    server: ${escapeYaml(hp.host)}\n    port: ${hp.port}\n    uuid: ${escapeYaml(uuid)}\n    password: ${escapeYaml(password)}\n    sni: ${escapeYaml(sni)}`
    };
  }

  if (lower.startsWith('ss://')) {
    let userInfo = '';
    let hostPart = '';
    const at = main.lastIndexOf('@');
    if (at >= 0) {
      const rawAuth = main.slice(0, at);
      hostPart = main.slice(at + 1).split('/')[0];
      userInfo = tryDecodeBase64(rawAuth) ?? safeDecodeComponent(rawAuth);
    } else {
      const decoded = tryDecodeBase64(main);
      if (!decoded) return null;
      const dat = decoded.lastIndexOf('@');
      if (dat < 0) return null;
      userInfo = decoded.slice(0, dat);
      hostPart = decoded.slice(dat + 1).split('/')[0];
    }
    const colon = userInfo.indexOf(':');
    if (colon < 0) return null;
    const cipher = userInfo.slice(0, colon).trim();
    const password = userInfo.slice(colon + 1);
    const hp = splitHostPort(hostPart);
    if (!hp) return null;
    const name = frag || `ss-${hp.host}-${index}`;
    return {
      name,
      block: `  - name: ${escapeYaml(name)}\n    type: ss\n    server: ${escapeYaml(hp.host)}\n    port: ${hp.port}\n    cipher: ${escapeYaml(cipher)}\n    password: ${escapeYaml(password)}\n    udp: true`
    };
  }

  if (lower.startsWith('vmess://')) {
    const decoded = tryDecodeBase64(body);
    if (!decoded) return null;
    try {
      const obj = JSON.parse(decoded) as Record<string, string | number>;
      const host = String(obj['add'] ?? '');
      const port = parseInt(String(obj['port'] ?? '0'), 10);
      const uuid = String(obj['id'] ?? '');
      if (!host || !uuid || port <= 0 || port > 65535) return null;
      const name = String(obj['ps'] ?? '') || `vmess-${host}-${index}`;
      const aid = parseInt(String(obj['aid'] ?? '0'), 10) || 0;
      const net = String(obj['net'] ?? 'tcp') || 'tcp';
      const tlsRaw = String(obj['tls'] ?? '').toLowerCase();
      const tls = tlsRaw === 'tls' || tlsRaw === 'true' || tlsRaw === '1' ? 'true' : 'false';
      const sni = String(obj['sni'] ?? '');
      let block = `  - name: ${escapeYaml(name)}\n    type: vmess\n    server: ${escapeYaml(host)}\n    port: ${port}\n    uuid: ${escapeYaml(uuid)}\n    alterId: ${aid}\n    cipher: auto\n    tls: ${tls}\n    network: ${escapeYaml(net)}`;
      if (sni) block += `\n    servername: ${escapeYaml(sni)}`;
      return { name, block };
    } catch (_) {
      return null;
    }
  }

  return null;
}

function buildMinimalYaml(names: string[], blocks: string[]): string {
  let sb = 'mixed-port: 7890\nmode: rule\nproxies:\n';
  for (const b of blocks) sb += `${b}\n`;
  sb += 'proxy-groups:\n  - name: "PROXY"\n    type: select\n    proxies:\n';
  for (const n of names) sb += `      - ${escapeYaml(n)}\n`;
  sb += '      - "DIRECT"\nrules:\n  - MATCH,PROXY\n';
  return sb;
}

export class ImportPayloadParser {
  static looksLikeClashYaml(text: string): boolean {
    const lines = text.split('\n');
    for (const rawLine of lines) {
      if (rawLine.startsWith(' ') || rawLine.startsWith('\t')) continue;
      const line = stripBomAndTrim(rawLine);
      if (!line || line.startsWith('#')) continue;
      if (
        line.startsWith('proxies:') ||
        line.startsWith('proxy-groups:') ||
        line.startsWith('proxy-providers:') ||
        line.startsWith('mixed-port:') ||
        line.startsWith('rules:') ||
        line.startsWith('rule-providers:')
      ) {
        return true;
      }
    }
    return false;
  }

  static parse(rawInput: string): ImportPayloadResult {
    return ImportPayloadParser.parseInternal(rawInput, 0, false);
  }

  private static parseInternal(rawInput: string, depth: number, fromBase64: boolean): ImportPayloadResult {
    const cleaned = stripBomAndTrim(rawInput);
    if (!cleaned) {
      return { ok: false, sourceLabel: '', subscriptionUrl: '', yamlContent: '', nodeCount: 0, decodedFromBase64: fromBase64, error: makeError('IMPORT_EMPTY', 'Import payload is empty') };
    }
    const lower = cleaned.toLowerCase();

    // 1) clash:// or clashmeta:// deep link
    if (lower.startsWith('clash://') || lower.startsWith('clashmeta://')) {
      const { query } = splitMainQueryFrag(cleaned);
      const targetUrl = stripBomAndTrim(query.get('url') ?? '');
      if (targetUrl && isRemoteHttpUrl(targetUrl)) {
        return { ok: true, kind: 'RemoteSubscription', sourceLabel: 'deep-link', subscriptionUrl: targetUrl, yamlContent: '', nodeCount: 0, decodedFromBase64: fromBase64 };
      }
      return { ok: false, sourceLabel: '', subscriptionUrl: '', yamlContent: '', nodeCount: 0, decodedFromBase64: fromBase64, error: makeError('IMPORT_BAD_DEEPLINK_URL', 'Deep link url= parameter is missing or invalid', `prefix=${preview(cleaned)}`) };
    }

    // 2) Direct http(s):// URL
    if (isRemoteHttpUrl(cleaned)) {
      return { ok: true, kind: 'RemoteSubscription', sourceLabel: 'direct-url', subscriptionUrl: cleaned, yamlContent: '', nodeCount: 0, decodedFromBase64: fromBase64 };
    }

    // 3) Single or multi-line node share URI(s)
    const lines = cleaned.split('\n');
    const names: string[] = [];
    const blocks: string[] = [];
    let nodeLines = 0;
    let firstBad = '';
    for (const rawLine of lines) {
      const line = stripBomAndTrim(rawLine);
      if (!line) continue;
      if (isNodeUri(line)) {
        nodeLines++;
        const parsed = parseNodeToYaml(line, nodeLines);
        if (parsed) {
          names.push(parsed.name);
          blocks.push(parsed.block);
        } else if (!firstBad) {
          firstBad = preview(line);
        }
      }
    }
    if (nodeLines > 0) {
      if (blocks.length > 0) {
        return {
          ok: true,
          kind: 'NodeShareYaml',
          sourceLabel: fromBase64 ? 'base64-node-uri' : 'node-uri',
          subscriptionUrl: '',
          yamlContent: buildMinimalYaml(names, blocks),
          nodeCount: blocks.length,
          decodedFromBase64: fromBase64
        };
      }
      return { ok: false, sourceLabel: '', subscriptionUrl: '', yamlContent: '', nodeCount: 0, decodedFromBase64: fromBase64, error: makeError('IMPORT_INVALID_NODE_URI', 'Detected node URI scheme but failed to parse fields', `prefix=${firstBad}`) };
    }

    // 4) Base64 payload
    if (depth < 1) {
      const decoded = tryDecodeBase64(cleaned);
      if (decoded) {
        const trimmed = stripBomAndTrim(decoded);
        if (trimmed && trimmed !== cleaned) {
          const inner = ImportPayloadParser.parseInternal(trimmed, depth + 1, true);
          if (inner.ok) return inner;
        }
      }
    }

    // 5) Plaintext Clash YAML
    if (ImportPayloadParser.looksLikeClashYaml(cleaned)) {
      return {
        ok: true,
        kind: 'PlainYaml',
        sourceLabel: fromBase64 ? 'base64-yaml' : 'plain-yaml',
        subscriptionUrl: '',
        yamlContent: cleaned,
        nodeCount: 0,
        decodedFromBase64: fromBase64
      };
    }

    return {
      ok: false,
      sourceLabel: '',
      subscriptionUrl: '',
      yamlContent: '',
      nodeCount: 0,
      decodedFromBase64: fromBase64,
      error: makeError('IMPORT_UNRECOGNIZED', 'Unrecognized import payload format', `len=${cleaned.length}, prefix=${preview(cleaned)}`)
    };
  }
}
