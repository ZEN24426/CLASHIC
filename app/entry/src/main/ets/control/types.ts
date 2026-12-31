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
  method: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE' | 'HEAD';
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
export const DEFAULT_PROBE_URL: string = 'http://www.gstatic.com/generate_204';

export interface ProfileSummary {
  nodeCount: number;
  groupCount: number;
  ruleCount: number;
  nodeNames: string[];
  groupNames: string[];
}

function stripYamlInlineComment(value: string): string {
  let inSingle = false;
  let inDouble = false;
  for (let i = 0; i < value.length; i++) {
    const ch = value[i];
    if (ch === "'" && !inDouble) {
      if (inSingle && i + 1 < value.length && value[i + 1] === "'") {
        i++;
        continue;
      }
      inSingle = !inSingle;
    } else if (ch === '"' && !inSingle) {
      if (inDouble && ch === '"' && value[i - 1] === '\\') continue;
      inDouble = !inDouble;
    } else if (ch === '#' && !inSingle && !inDouble) {
      if (i === 0 || value[i - 1] === ' ' || value[i - 1] === '\t') {
        return value.slice(0, i).trim();
      }
    }
  }
  return value.trim();
}

function unquoteYamlScalar(raw: string): string {
  const s = stripYamlInlineComment(raw);
  if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
    return s.slice(1, -1).replace(/\\"/g, '"').replace(/\\\\/g, '\\');
  }
  if (s.length >= 2 && s.startsWith("'") && s.endsWith("'")) {
    return s.slice(1, -1).replace(/''/g, "'");
  }
  return s;
}

function extractNameFromFlowObject(objText: string): string | null {
  let i = 0;
  const len = objText.length;
  while (i < len) {
    while (i < len && (objText[i] === ' ' || objText[i] === '\t' || objText[i] === ',' || objText[i] === '{')) i++;
    if (i >= len || objText[i] === '}') break;

    let key = '';
    if (objText[i] === '"' || objText[i] === "'") {
      const q = objText[i++];
      const start = i;
      while (i < len) {
        if (q === '"' && objText[i] === '\\' && i + 1 < len) { i += 2; continue; }
        if (q === "'" && objText[i] === "'" && i + 1 < len && objText[i + 1] === "'") { i += 2; continue; }
        if (objText[i] === q) break;
        i++;
      }
      key = objText.slice(start, i);
      if (i < len) i++;
    } else {
      const start = i;
      while (i < len && objText[i] !== ':' && objText[i] !== ',' && objText[i] !== '}') i++;
      key = objText.slice(start, i).trim();
    }

    while (i < len && (objText[i] === ' ' || objText[i] === '\t')) i++;
    if (i >= len || objText[i] !== ':') {
      while (i < len && objText[i] !== ',' && objText[i] !== '}') i++;
      continue;
    }
    i++; // skip ':'
    while (i < len && (objText[i] === ' ' || objText[i] === '\t')) i++;

    let val = '';
    if (i < len && (objText[i] === '"' || objText[i] === "'")) {
      const q = objText[i++];
      const start = i;
      while (i < len) {
        if (q === '"' && objText[i] === '\\' && i + 1 < len) { i += 2; continue; }
        if (q === "'" && objText[i] === "'" && i + 1 < len && objText[i + 1] === "'") { i += 2; continue; }
        if (objText[i] === q) break;
        i++;
      }
      val = objText.slice(start, i);
      if (q === '"') val = val.replace(/\\"/g, '"').replace(/\\\\/g, '\\');
      else val = val.replace(/''/g, "'");
      if (i < len) i++;
      while (i < len && objText[i] !== ',' && objText[i] !== '}') i++;
    } else {
      let depth = 0;
      const start = i;
      while (i < len) {
        const c = objText[i];
        if (c === '{' || c === '[') depth++;
        else if (c === '}') {
          if (depth === 0) break;
          depth--;
        } else if (c === ']') {
          if (depth > 0) depth--;
        } else if (c === ',' && depth === 0) {
          break;
        }
        i++;
      }
      val = stripYamlInlineComment(objText.slice(start, i));
    }

    if (key === 'name' && val.length > 0) return val;
  }
  return null;
}

function extractNamesFromFlowSequence(text: string): string[] {
  const out: string[] = [];
  let depth = 0;
  let objStart = -1;
  let inSingle = false;
  let inDouble = false;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (ch === "'" && !inDouble) {
      if (inSingle && i + 1 < text.length && text[i + 1] === "'") { i++; continue; }
      inSingle = !inSingle;
      continue;
    }
    if (ch === '"' && !inSingle) {
      if (inDouble && text[i - 1] === '\\') continue;
      inDouble = !inDouble;
      continue;
    }
    if (inSingle || inDouble) continue;
    if (ch === '{') {
      if (depth === 0) objStart = i;
      depth++;
    } else if (ch === '}') {
      if (depth > 0) depth--;
      if (depth === 0 && objStart >= 0) {
        const name = extractNameFromFlowObject(text.slice(objStart, i + 1));
        if (name) out.push(name);
        objStart = -1;
      }
    }
  }
  return out;
}

function countFlowRules(text: string): number {
  const trimmed = text.trim();
  if (!trimmed.startsWith('[') || !trimmed.endsWith(']')) return 0;
  const inner = trimmed.slice(1, -1).trim();
  if (!inner) return 0;
  // If rules are quoted (e.g. ["DOMAIN,a.com,G1", "MATCH,G1"]), count quoted elements.
  if (inner.startsWith('"') || inner.startsWith("'")) {
    let count = 0;
    let i = 0;
    while (i < inner.length) {
      while (i < inner.length && (inner[i] === ' ' || inner[i] === '\t' || inner[i] === ',')) i++;
      if (i >= inner.length) break;
      const q = inner[i];
      if (q === '"' || q === "'") {
        i++;
        while (i < inner.length) {
          if (q === '"' && inner[i] === '\\' && i + 1 < inner.length) { i += 2; continue; }
          if (q === "'" && inner[i] === "'" && i + 1 < inner.length && inner[i + 1] === "'") { i += 2; continue; }
          if (inner[i] === q) { i++; break; }
          i++;
        }
        count++;
      } else {
        while (i < inner.length && inner[i] !== ',') i++;
        count++;
      }
    }
    return count;
  }
  // Unquoted single inline rule like [MATCH,G1]
  return 1;
}

function parseTopLevelSectionKey(line: string): { key: string; rest: string } | null {
  const trimmed = line.trim();
  if (!trimmed || trimmed.startsWith('-') || trimmed.startsWith('#')) return null;
  const m = /^(?:"([^"]+)"|'([^']+)'|([A-Za-z0-9_-]+))\s*:(.*)$/.exec(trimmed);
  if (!m) return null;
  const key = m[1] ?? m[2] ?? m[3] ?? '';
  const rest = stripYamlInlineComment(m[4] ?? '');
  return { key, rest };
}

function countLeadingIndent(line: string): number {
  let n = 0;
  for (let i = 0; i < line.length; i++) {
    if (line[i] === ' ') n++;
    else if (line[i] === '\t') n += 2;
    else break;
  }
  return n;
}

/**
 * Lightweight pure-TS YAML summary parser used solely for UI display.
 * Supports block sequences, flow sequences (`- { name: ... }`, `proxies: [{...}]`),
 * unindented sequence items, quoted keys/values, mixed indentation, and comments.
 * Imposes zero restriction or health-group gate on the profile.
 */
export function summarizeProfileYaml(yaml: string): ProfileSummary {
  let section: '' | 'proxies' | 'proxy-groups' | 'rules' = '';
  const nodeNames: string[] = [];
  const groupNames: string[] = [];
  let ruleCount = 0;
  let itemKeyIndent = -1;
  let pendingFlowBuffer = '';

  const pushName = (sec: 'proxies' | 'proxy-groups', name: string): void => {
    if (!name) return;
    if (sec === 'proxies') nodeNames.push(name);
    else groupNames.push(name);
  };

  const cleaned = yaml.replace(/^\uFEFF/, '');
  const lines = cleaned.split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i];
    const trimmed = raw.trim();
    if (!trimmed || trimmed.startsWith('#')) continue;

    const indent = countLeadingIndent(raw);
    const isSeqItem = trimmed === '-' || trimmed.startsWith('- ') || trimmed.startsWith('-\t') || trimmed.startsWith('-{') || trimmed.startsWith('-[');

    if (pendingFlowBuffer.length > 0 && (section === 'proxies' || section === 'proxy-groups')) {
      pendingFlowBuffer += ' ' + stripYamlInlineComment(trimmed);
      if (trimmed.includes(']')) {
        for (const n of extractNamesFromFlowSequence(pendingFlowBuffer)) {
          pushName(section, n);
        }
        pendingFlowBuffer = '';
      }
      continue;
    }

    if (indent === 0 && !isSeqItem) {
      const top = parseTopLevelSectionKey(raw);
      itemKeyIndent = -1;
      pendingFlowBuffer = '';
      if (top) {
        if (top.key === 'proxies' || top.key === 'proxy-groups' || top.key === 'rules') {
          section = top.key;
          if (top.rest.startsWith('[')) {
            if (section === 'rules') {
              ruleCount += countFlowRules(top.rest);
            } else if (top.rest.includes(']')) {
              for (const n of extractNamesFromFlowSequence(top.rest)) {
                pushName(section, n);
              }
            } else {
              pendingFlowBuffer = top.rest;
            }
          }
        } else {
          section = '';
        }
      } else {
        section = '';
      }
      continue;
    }

    if (section === 'rules') {
      if (isSeqItem) ruleCount++;
      continue;
    }

    if (section === 'proxies' || section === 'proxy-groups') {
      if (isSeqItem) {
        const afterDash = trimmed.slice(1).trim();
        itemKeyIndent = -1;
        if (afterDash.startsWith('{')) {
          const name = extractNameFromFlowObject(afterDash);
          if (name) pushName(section, name);
        } else if (afterDash.length > 0) {
          const km = /^(?:"([^"]+)"|'([^']+)'|([A-Za-z0-9_-]+))\s*:\s*(.*)$/.exec(afterDash);
          if (km) {
            const key = km[1] ?? km[2] ?? km[3] ?? '';
            itemKeyIndent = indent + 2;
            if (key === 'name') {
              const val = unquoteYamlScalar(km[4] ?? '');
              if (val.length > 0) pushName(section, val);
            }
          }
        }
      } else if (trimmed.startsWith('{')) {
        const name = extractNameFromFlowObject(trimmed);
        if (name) pushName(section, name);
      } else {
        const km = /^(?:"([^"]+)"|'([^']+)'|([A-Za-z0-9_-]+))\s*:\s*(.*)$/.exec(trimmed);
        if (km) {
          if (itemKeyIndent < 0) itemKeyIndent = indent;
          if (indent === itemKeyIndent) {
            const key = km[1] ?? km[2] ?? km[3] ?? '';
            if (key === 'name') {
              const val = unquoteYamlScalar(km[4] ?? '');
              if (val.length > 0) pushName(section, val);
            }
          }
        }
      }
    }
  }
  return {
    nodeCount: nodeNames.length,
    groupCount: groupNames.length,
    ruleCount,
    nodeNames,
    groupNames
  };
}

/**
 * Extracts optional top-level `secret` for external-controller Bearer auth.
 */
export function extractControllerSecret(yaml: string): string {
  const lines = yaml.replace(/^\uFEFF/, '').split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i];
    const trimmed = raw.trim();
    if (!trimmed || trimmed.startsWith('#') || trimmed.startsWith('-')) continue;
    if (countLeadingIndent(raw) !== 0) continue;
    const m = /^(?:"secret"|'secret'|secret)\s*:\s*(.*)$/.exec(trimmed);
    if (m) {
      return unquoteYamlScalar(m[1] ?? '');
    }
  }
  return '';
}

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

export interface NodeDelayEntry {
  node: string;
  delayMs: number;
}

export interface GroupDelayResult {
  groupName: string;
  delays: Array<NodeDelayEntry>;
}

export interface ConnectionSnapshotItem {
  id: string;
  host: string;
  destinationIP: string;
  destinationPort: string;
  network: string;
  type: string;
  chains: Array<string>;
  rule: string;
  rulePayload: string;
  upload: number;
  download: number;
  start: string;
}

export interface ConnectionsSnapshot {
  downloadTotal: number;
  uploadTotal: number;
  connections: Array<ConnectionSnapshotItem>;
}

export interface ControlLogEntry {
  level: string;
  payload: string;
  time: string;
}

export interface LogsFetchResult {
  entries: Array<ControlLogEntry>;
  windowOnly: boolean;
}

export interface RuleMatchRequest {
  host?: string;
  dstIp?: string;
  dstPort?: number;
  network?: string;
  srcIp?: string;
  process?: string;
}

export interface RuleMatchResult {
  mode: string;
  matched: boolean;
  ruleType: string;
  rulePayload: string;
  adapter: string;
  chain: Array<string>;
}
