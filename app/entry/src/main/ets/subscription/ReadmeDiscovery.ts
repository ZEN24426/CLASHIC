import { checkedUrl } from './SubscriptionMigration.ts';
import type { ParsedUrl, UrlParser } from './SubscriptionMigration.ts';

export interface ReadmeSite {
  origin: string;
  host: string;
  latency: number;
}

export interface ReadmeDiscoveryTransport {
  /** Read a checked HTTPS URL without credentials, with a bounded response. */
  read(url: string): Promise<string | null>;
  /** Probe a checked HTTPS origin without sending credentials. */
  probe(origin: string): Promise<boolean>;
}

const MAX_SOURCE_LENGTH = 2048;
const MAX_README_LENGTH = 256 * 1024;
const MAX_SITES = 16;
const PROBE_WORKERS = 4;
const DEFAULT_README = 'README.md';
const GITHUB_HOSTS: string[] = ['github.com', 'www.github.com'];
const GITHUB_RAW_HOSTS: string[] = ['raw.githubusercontent.com', 'raw.github.com'];
const GITEE_HOSTS: string[] = ['gitee.com', 'www.gitee.com'];
const CDN_MIRRORS: string[] = ['cdn.jsdelivr.net', 'fastly.jsdelivr.net', 'gcore.jsdelivr.net'];
const CDN_HOSTS: string[] = CDN_MIRRORS.concat('testingcf.jsdelivr.net');
const IGNORED_HOSTS: string[] = [
  'github.com', 'githubusercontent.com', 'raw.github.com', 'gitee.com', 'jsdelivr.net',
  'shields.io', 'badgen.net', 'badge.fury.io', 'codecov.io', 'coveralls.io', 'travis-ci.com',
  'discord.com', 'discord.gg', 't.me', 'telegram.me', 'telegram.org', 'twitter.com', 'x.com',
  'facebook.com', 'instagram.com', 'linkedin.com', 'reddit.com', 'youtube.com', 'youtu.be',
  'bilibili.com', 'weibo.com', 'qq.com', 'linktr.ee'
];

function publicUrl(value: string, parser: UrlParser): ParsedUrl | undefined {
  if (value.length > MAX_SOURCE_LENGTH || !/^https:\/\//i.test(value) || value.includes('?')) return undefined;
  try {
    const url: ParsedUrl = checkedUrl(value, parser);
    return /\.(?:test|example|invalid|alt)$/i.test(url.hostname) ? undefined : url;
  } catch (_) {
    return undefined;
  }
}

function repositoryPart(value: string): boolean {
  return /^[a-z0-9_-][a-z0-9_.-]{0,99}$/i.test(value);
}

function readmePath(parts: string[]): string | undefined {
  for (const part of parts) {
    let decoded: string;
    try { decoded = decodeURIComponent(part); } catch (_) { return undefined; }
    if (decoded === '' || decoded === '.' || decoded === '..' || /[/\\\u0000-\u001f\u007f]/.test(decoded)) return undefined;
  }
  return parts.join('/');
}

function githubFiles(owner: string, repo: string, ref: string, path: string, qualifiedRef: string = ref): string[] {
  const raw: string = 'https://raw.githubusercontent.com/' + owner + '/' + repo + '/' + qualifiedRef + '/' + path;
  const cdnPath: string = '/gh/' + owner + '/' + repo + '@' + ref + '/' + path;
  return [raw].concat(CDN_MIRRORS.map((host: string): string => 'https://' + host + cdnPath));
}

function giteeFile(owner: string, repo: string, ref: string, path: string): string {
  return 'https://gitee.com/' + owner + '/' + repo + '/raw/' + ref + '/' + path;
}

function repositoryPage(parts: string[], gitee: boolean): string[] {
  const owner: string = parts[0] ?? '';
  const repo: string = (parts[1] ?? '').replace(/\.git$/i, '');
  if (!repositoryPart(owner) || !repositoryPart(repo)) return [];
  if (parts.length === 2) {
    if (gitee) return [giteeFile(owner, repo, 'main', DEFAULT_README), giteeFile(owner, repo, 'master', DEFAULT_README)];
    return githubFiles(owner, repo, 'main', DEFAULT_README).concat(githubFiles(owner, repo, 'master', DEFAULT_README));
  }
  const view: string = parts[2];
  const qualified: boolean = !gitee && parts[3] === 'refs' && (parts[4] === 'heads' || parts[4] === 'tags');
  const refIndex: number = qualified ? 5 : 3;
  const ref: string = parts[refIndex] ?? '';
  if (!repositoryPart(ref) || !['blob', 'raw', 'tree'].includes(view)) return [];
  const pathParts: string[] = parts.slice(refIndex + 1);
  if (view === 'tree') pathParts.push(DEFAULT_README);
  const path: string | undefined = readmePath(pathParts);
  if (!path) return [];
  return gitee ? [giteeFile(owner, repo, ref, path)] :
    githubFiles(owner, repo, ref, path, parts.slice(3, refIndex + 1).join('/'));
}

function githubRaw(parts: string[], original: string): string[] {
  const owner: string = parts[0] ?? '';
  const repo: string = parts[1] ?? '';
  if (!repositoryPart(owner) || !repositoryPart(repo)) return [];
  const qualified: boolean = parts[2] === 'refs' && (parts[3] === 'heads' || parts[3] === 'tags');
  const refIndex: number = qualified ? 4 : 2;
  const ref: string = parts[refIndex] ?? '';
  const path: string | undefined = readmePath(parts.slice(refIndex + 1));
  if (!repositoryPart(ref) || !path) return [];
  const sources: string[] = githubFiles(owner, repo, ref, path, parts.slice(2, refIndex + 1).join('/'));
  if (!sources.includes(original)) sources.unshift(original);
  return sources;
}

function cdnReadme(parts: string[], url: ParsedUrl): string[] {
  if (parts[0] !== 'gh') return [url.href];
  const owner: string = parts[1] ?? '';
  const repoRef: string[] = (parts[2] ?? '').split('@');
  const repo: string = repoRef[0];
  if (!repositoryPart(owner) || !repositoryPart(repo) || repoRef.length > 2) return [];
  const pathParts: string[] = parts.slice(3);
  if (pathParts.length === 0 || url.href.endsWith('/')) pathParts.push(DEFAULT_README);
  const path: string | undefined = readmePath(pathParts);
  if (!path) return [];
  const ref: string = repoRef[1] ?? '';
  if (ref === '') {
    if (repoRef.length !== 1) return [];
    return [url.origin + '/gh/' + owner + '/' + repo + '/' + path]
      .concat(githubFiles(owner, repo, 'main', path), githubFiles(owner, repo, 'master', path));
  }
  if (!repositoryPart(ref)) return [];
  const pinned: string = url.origin + '/gh/' + owner + '/' + repo + '@' + ref + '/' + path;
  const sources: string[] = githubFiles(owner, repo, ref, path);
  return [pinned].concat(sources.filter((source: string): boolean => source !== pinned));
}

export function readmeCandidates(input: string, parser: UrlParser): string[] {
  const url: ParsedUrl | undefined = publicUrl(input.trim(), parser);
  if (url === undefined) return [];
  const parts: string[] = url.href.slice(url.origin.length + 1).replace(/\/$/, '').split('/');
  const host: string = url.hostname;
  // Repository URL forms are defined on the canonical HTTPS platform ports.
  if (url.origin !== 'https://' + host) return [url.href];
  if (GITHUB_HOSTS.includes(host)) return repositoryPage(parts, false);
  if (GITEE_HOSTS.includes(host)) return repositoryPage(parts, true);
  if (GITHUB_RAW_HOSTS.includes(host)) return githubRaw(parts, url.href);
  if (CDN_HOSTS.includes(host)) return cdnReadme(parts, url);
  return [url.href];
}

function isIgnoredHost(host: string): boolean {
  return IGNORED_HOSTS.some((domain: string): boolean => host === domain || host.endsWith('.' + domain));
}

function mirrorPath(candidate: string): string {
  const start = 'https://'.length;
  const slash = candidate.indexOf('/', start);
  if (slash < 0 || !CDN_HOSTS.includes(candidate.slice(start, slash))) return '';
  return candidate.startsWith('/gh/', slash) ? candidate.slice(slash) : '';
}

async function readCandidate(transport: ReadmeDiscoveryTransport, candidate: string): Promise<string | null> {
  try { return await transport.read(candidate); } catch (_) { return null; }
}

export function findReadmeOrigins(text: string, parser: UrlParser): string[] {
  const contents: string = text.slice(0, MAX_README_LENGTH)
    .replace(/<img\b[^<>]{0,2048}>/gi, ' ')
    .replace(/!\[[^[\]\r\n]{0,256}\]\([^()\r\n]{0,2048}\)/g, ' ');
  const token: RegExp = /https:\/\/[^\s<>"'()[\]{}\x60，。；：！？、（）【】《》“”‘’]+/gi;
  const origins: Set<string> = new Set<string>();
  let match: RegExpExecArray | null = token.exec(contents);
  while (match !== null && origins.size < MAX_SITES) {
    const start: number = match.index;
    const candidate: string = match[0];
    const end: number = start + candidate.length;
    const before: string = contents.charAt(start - 1);
    const after: string = contents.charAt(end);
    const value: string = /[)'>"\x60]/.test(after) ? candidate : candidate.replace(/[.,;!]+$/, '');
    // An apparent delimiter inside userinfo must not turn the prefix into a site.
    const userinfo: boolean = /[()[\]{}'"]/.test(after) && /^[^\s<>]{0,2048}@/.test(contents.slice(end + 1, end + 2050));
    if (!userinfo && !/[a-z0-9+./_@%?=&;#-]/i.test(before) && /^https:\/\/[^/?#]+\/?$/i.test(value)) {
      const url: ParsedUrl | undefined = publicUrl(value, parser);
      if (url !== undefined && !isIgnoredHost(url.hostname)) origins.add(url.origin);
    }
    match = token.exec(contents);
  }
  return Array.from(origins);
}

export async function discoverReadmeSites(input: string, parser: UrlParser, transport: ReadmeDiscoveryTransport,
  isCurrent: () => boolean = (): boolean => true): Promise<ReadmeSite[]> {
  if (!isCurrent()) return [];
  const candidates: string[] = readmeCandidates(input, parser);
  if (candidates.length === 0) throw new Error('invalid-source');
  let read: boolean = false;
  let origins: string[] = [];
  let position = 0;
  while (position < candidates.length && origins.length === 0) {
    if (!isCurrent()) return [];
    const candidate = candidates[position++];
    const path = mirrorPath(candidate);
    const pending: Promise<string | null>[] = [readCandidate(transport, candidate)];
    // Race the network waits for equivalent CDN paths, then evaluate them in
    // configured order. Different repository branches keep their priority.
    while (path && position < candidates.length && mirrorPath(candidates[position]) === path && isCurrent()) {
      pending.push(readCandidate(transport, candidates[position++]));
    }
    for (const attempt of pending) {
      const text = await attempt;
      if (!isCurrent()) return [];
      if (text === null) continue;
      read = true;
      origins = findReadmeOrigins(text, parser);
      if (origins.length > 0) break;
    }
  }
  if (!isCurrent()) return [];
  if (!read) throw new Error('source-unavailable');
  const sites: ReadmeSite[] = new Array<ReadmeSite>(origins.length);
  let next: number = 0;
  const probe = async (): Promise<void> => {
    while (next < origins.length && isCurrent()) {
      const index = next++;
      const origin: string = origins[index];
      const started: number = Date.now();
      let reachable: boolean;
      try { reachable = await transport.probe(origin); } catch (_) { reachable = false; }
      if (!isCurrent()) return;
      sites[index] = { origin, host: origin.slice('https://'.length),
        latency: reachable ? Math.max(0, Date.now() - started) : -1 };
    }
  };
  const workers: Promise<void>[] = [];
  for (let i = 0; i < Math.min(PROBE_WORKERS, origins.length); i++) workers.push(probe());
  await Promise.all(workers);
  if (!isCurrent()) return [];
  return sites.sort((a: ReadmeSite, b: ReadmeSite): number => {
    if (a.latency === b.latency) return 0;
    if (a.latency < 0) return 1;
    if (b.latency < 0) return -1;
    return a.latency - b.latency;
  });
}
