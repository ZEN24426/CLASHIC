/** Managed core top-level YAML keys. The launch overlay removes any
 * column-0 definition of these keys from the subscription document and
 * prepends the user's stored values, so a profile never needs re-import to
 * apply them. Keep the spelling exactly as the core expects. */
export type CoreLogLevel = 'debug' | 'info' | 'warning' | 'error' | 'silent';

export interface CoreSettings {
  logLevel: CoreLogLevel;
  ipv6: boolean;
  unifiedDelay: boolean;
  tcpConcurrent: boolean;
}

interface StoredCoreSettings {
  version: number;
  logLevel: string;
  ipv6: boolean;
  unifiedDelay: boolean;
  tcpConcurrent: boolean;
}

export interface CoreSettingsBackend {
  read(): Promise<string | undefined>;
  write(value: string): Promise<void>;
}

export const DEFAULT_CORE_SETTINGS: CoreSettings = {
  logLevel: 'info', ipv6: false, unifiedDelay: true, tcpConcurrent: true
};

const CORE_LOG_LEVELS: string[] = ['debug', 'info', 'warning', 'error', 'silent'];
// The restricted resource plan rejects every explicit top-level IPv6 value
// (configimport README: "every explicit IPv6 setting remains unsupported"),
// so the overlay must never inject or strip `ipv6`. The stored setting is
// kept for a future core that supports it, but it is not applied to the
// launch document.
const MANAGED_CORE_KEYS: string[] = ['log-level', 'unified-delay', 'tcp-concurrent'];
const MAX_SETTINGS_LENGTH = 256;

export function isCoreLogLevel(level: string): boolean {
  return CORE_LOG_LEVELS.indexOf(level) >= 0;
}

export function formatCoreSettings(settings: CoreSettings): string {
  const payload: StoredCoreSettings = {
    version: 1, logLevel: settings.logLevel, ipv6: settings.ipv6,
    unifiedDelay: settings.unifiedDelay, tcpConcurrent: settings.tcpConcurrent
  };
  return JSON.stringify(payload);
}

/** Strict single canonical form. A malformed, reordered or truncated value is
 * an error; callers must surface it instead of silently using defaults. */
export function parseCoreSettings(text: string): CoreSettings {
  if (typeof text !== 'string' || text.length === 0 || text.length > MAX_SETTINGS_LENGTH) {
    throw new Error('core settings unavailable');
  }
  const raw = JSON.parse(text) as StoredCoreSettings;
  if (typeof raw !== 'object' || raw === null || Array.isArray(raw) || Object.keys(raw).length !== 5 ||
    raw.version !== 1 || typeof raw.logLevel !== 'string' || !isCoreLogLevel(raw.logLevel) ||
    typeof raw.ipv6 !== 'boolean' || typeof raw.unifiedDelay !== 'boolean' || typeof raw.tcpConcurrent !== 'boolean') {
    throw new Error('core settings unavailable');
  }
  const settings: CoreSettings = {
    logLevel: raw.logLevel as CoreLogLevel, ipv6: raw.ipv6,
    unifiedDelay: raw.unifiedDelay, tcpConcurrent: raw.tcpConcurrent
  };
  // The app writes one canonical representation; reject hand-edited variants.
  if (text !== formatCoreSettings(settings)) throw new Error('core settings unavailable');
  return settings;
}

/** YAML mapping lines the launch overlay injects for the stored settings.
 * `ipv6` is deliberately absent: the restricted plan rejects any explicit
 * top-level IPv6 value, so injecting it (even `false`) can reject a document
 * that preflight accepted. */
export function coreSettingsOverlayLines(settings: CoreSettings): string[] {
  const lines: string[] = [];
  lines.push(`log-level: ${settings.logLevel}`);
  lines.push(`unified-delay: ${settings.unifiedDelay}`);
  lines.push(`tcp-concurrent: ${settings.tcpConcurrent}`);
  return lines;
}

function isManagedTopLevelKeyLine(line: string): boolean {
  for (const key of MANAGED_CORE_KEYS) {
    if (line.startsWith(key) && line.length > key.length && line.charAt(key.length) === ':') return true;
  }
  return false;
}

/** Text-level patch: drop existing column-0 managed key lines (with any
 * indented continuation a block scalar may have) and insert the overlay lines
 * at the document head, after a leading `---` separator when present. Only
 * top-level keys are touched; list items, comments and nested mappings are
 * preserved verbatim. */
export function patchCoreYamlOverlay(text: string, overlayLines: string[]): string {
  const lines: string[] = text.split('\n');
  const kept: string[] = [];
  let skippingContinuation = false;
  for (const line of lines) {
    if (skippingContinuation) {
      if (line.length > 0 && (line.charAt(0) === ' ' || line.charAt(0) === '\t')) continue;
      skippingContinuation = false;
    }
    if (isManagedTopLevelKeyLine(line)) {
      skippingContinuation = true;
      continue;
    }
    kept.push(line);
  }
  const insertAt = kept.length > 0 && kept[0].trim() === '---' ? 1 : 0;
  const head: string[] = kept.slice(0, insertAt);
  const tail: string[] = kept.slice(insertAt);
  return head.concat(overlayLines, tail).join('\n');
}

/** Copy the current values so a caller cannot mutate the store's state. */
function copyCoreSettings(settings: CoreSettings): CoreSettings {
  return { logLevel: settings.logLevel, ipv6: settings.ipv6,
    unifiedDelay: settings.unifiedDelay, tcpConcurrent: settings.tcpConcurrent };
}

/**
 * Single-writer asynchronous store. All operations through this instance are
 * serialized. A missing key is a fresh install (defaults); a malformed or
 * unreadable key is an error the caller must surface. Does not protect
 * against independent writers in another process.
 */
export class CoreSettingsStore {
  private backend: CoreSettingsBackend;
  private queue: Promise<void> = Promise.resolve();
  private loaded: boolean = false;
  private settings: CoreSettings = DEFAULT_CORE_SETTINGS;

  constructor(backend: CoreSettingsBackend) { this.backend = backend; }

  private enqueue<T>(operation: () => Promise<T>): Promise<T> {
    const result = this.queue.then(async (): Promise<T> => operation());
    this.queue = result.then((): void => {}, (): void => {});
    return result;
  }

  load(): Promise<CoreSettings> {
    return this.enqueue(async (): Promise<CoreSettings> => {
      if (this.loaded) return copyCoreSettings(this.settings);
      const raw = await this.backend.read();
      const settings = raw === undefined ? DEFAULT_CORE_SETTINGS : parseCoreSettings(raw);
      this.settings = settings;
      this.loaded = true;
      return copyCoreSettings(settings);
    });
  }

  /** Validate and canonicalize before flushing; return the stored values only
   * after the backend confirms its write. */
  save(settings: CoreSettings): Promise<CoreSettings> {
    return this.enqueue(async (): Promise<CoreSettings> => {
      const canonical = parseCoreSettings(formatCoreSettings(settings));
      await this.backend.write(formatCoreSettings(canonical));
      this.settings = canonical;
      this.loaded = true;
      return copyCoreSettings(canonical);
    });
  }
}
