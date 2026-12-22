/**
 * Offline, name-based region grouping. This module never reads a profile,
 * persists anything, or controls the VPN. A caller must apply the enabled
 * node list to its routing/selection layer; hiding a group alone is not an
 * enforcement mechanism. Names and IDs may contain sensitive information.
 */
export type RegionId = 'hk' | 'mo' | 'tw' | 'jp' | 'sg' | 'kr' | 'us' | 'ca' |
  'uk' | 'de' | 'fr' | 'nl' | 'au' | 'in' | 'ru' | 'tr' | 'vn' | 'my' |
  'th' | 'ph' | 'id' | 'cn' | 'unknown';

export interface NamedNode { id: string; name: string; }
export interface RegionGroup { id: RegionId; label: string; enabled: boolean; nodes: NamedNode[]; }

interface RegionDefinition { id: RegionId; label: string; flags: string[]; names: RegExp[]; }

// English abbreviations require non-letter boundaries, but may be followed by
// a node number (HK01). Names matching more than one region remain unknown.
// CN is stricter because CN2 is commonly a transport label, not a location.
const REGIONS: RegionDefinition[] = [
  { id: 'hk', label: '香港', flags: ['🇭🇰'], names: [/香港|港区|港區/i, /(?:^|[^a-z])(?:hk|hkg)(?=$|[^a-z])/i, /(?:^|[^a-z])hong[\s-]*kong(?=$|[^a-z])/i] },
  { id: 'mo', label: '澳门', flags: ['🇲🇴'], names: [/澳门|澳門/i, /(?:^|[^a-z])(?:mo|macau|macao)(?=$|[^a-z])/i] },
  { id: 'tw', label: '台湾', flags: ['🇹🇼'], names: [/台湾|台灣|臺灣|台北|臺北|新北/i, /(?:^|[^a-z])(?:tw|twn|taiwan|taipei)(?=$|[^a-z])/i] },
  { id: 'jp', label: '日本', flags: ['🇯🇵'], names: [/日本|东京|東京|大阪|埼玉/i, /(?:^|[^a-z])(?:jp|jpn|japan|tokyo|osaka)(?=$|[^a-z])/i] },
  { id: 'sg', label: '新加坡', flags: ['🇸🇬'], names: [/新加坡|狮城|獅城/i, /(?:^|[^a-z])(?:sg|sgp|singapore)(?=$|[^a-z])/i] },
  { id: 'kr', label: '韩国', flags: ['🇰🇷'], names: [/韩国|韓國|首尔|首爾/i, /(?:^|[^a-z])(?:kr|kor|korea|seoul)(?=$|[^a-z])/i] },
  { id: 'us', label: '美国', flags: ['🇺🇸'], names: [/美国|美國|美西|美东|美東|洛杉矶|洛杉磯|西雅图|西雅圖|硅谷|矽谷|纽约|紐約|芝加哥|达拉斯|達拉斯/i, /(?:^|[^a-z])(?:us|usa|united[\s-]+states|los[\s-]+angeles|seattle|new[\s-]+york)(?=$|[^a-z])/i] },
  { id: 'ca', label: '加拿大', flags: ['🇨🇦'], names: [/加拿大|多伦多|多倫多|温哥华|溫哥華/i, /(?:^|[^a-z])(?:ca|can|canada|toronto|vancouver)(?=$|[^a-z])/i] },
  { id: 'uk', label: '英国', flags: ['🇬🇧'], names: [/英国|英國|伦敦|倫敦/i, /(?:^|[^a-z])(?:uk|gbr|britain|united[\s-]+kingdom|london)(?=$|[^a-z])/i] },
  { id: 'de', label: '德国', flags: ['🇩🇪'], names: [/德国|德國|法兰克福|法蘭克福/i, /(?:^|[^a-z])(?:de|deu|germany|frankfurt)(?=$|[^a-z])/i] },
  { id: 'fr', label: '法国', flags: ['🇫🇷'], names: [/法国|法國|巴黎/i, /(?:^|[^a-z])(?:fr|fra|france|paris)(?=$|[^a-z])/i] },
  { id: 'nl', label: '荷兰', flags: ['🇳🇱'], names: [/荷兰|荷蘭|阿姆斯特丹/i, /(?:^|[^a-z])(?:nl|nld|netherlands|amsterdam)(?=$|[^a-z])/i] },
  { id: 'au', label: '澳大利亚', flags: ['🇦🇺'], names: [/澳大利亚|澳大利亞|澳洲|悉尼|墨尔本|墨爾本/i, /(?:^|[^a-z])(?:au|aus|australia|sydney|melbourne)(?=$|[^a-z])/i] },
  { id: 'in', label: '印度', flags: ['🇮🇳'], names: [/印度(?!尼)|孟买|孟買/i, /(?:^|[^a-z])(?:ind|india|mumbai)(?=$|[^a-z])/i, /(?:^|[^a-z])in(?=[0-9])/i] },
  { id: 'ru', label: '俄罗斯', flags: ['🇷🇺'], names: [/俄罗斯|俄羅斯|莫斯科/i, /(?:^|[^a-z])(?:ru|rus|russia|moscow)(?=$|[^a-z])/i] },
  { id: 'tr', label: '土耳其', flags: ['🇹🇷'], names: [/土耳其|伊斯坦布尔|伊斯坦布爾/i, /(?:^|[^a-z])(?:tr|tur|turkey|turkiye|istanbul)(?=$|[^a-z])/i] },
  { id: 'vn', label: '越南', flags: ['🇻🇳'], names: [/越南|胡志明/i, /(?:^|[^a-z])(?:vn|vnm|vietnam)(?=$|[^a-z])/i] },
  { id: 'my', label: '马来西亚', flags: ['🇲🇾'], names: [/马来西亚|馬來西亞|吉隆坡/i, /(?:^|[^a-z])(?:my|mys|malaysia|kuala[\s-]+lumpur)(?=$|[^a-z])/i] },
  { id: 'th', label: '泰国', flags: ['🇹🇭'], names: [/泰国|泰國|曼谷/i, /(?:^|[^a-z])(?:th|tha|thailand|bangkok)(?=$|[^a-z])/i] },
  { id: 'ph', label: '菲律宾', flags: ['🇵🇭'], names: [/菲律宾|菲律賓|马尼拉|馬尼拉/i, /(?:^|[^a-z])(?:ph|phl|philippines|manila)(?=$|[^a-z])/i] },
  { id: 'id', label: '印度尼西亚', flags: ['🇮🇩'], names: [/印度尼西亚|印度尼西亞|印尼|雅加达|雅加達/i, /(?:^|[^a-z])(?:id|idn|indonesia|jakarta)(?=$|[^a-z])/i] },
  { id: 'cn', label: '中国大陆', flags: ['🇨🇳'], names: [/中国大陆|中國大陸|中国内地|中國內地|上海|北京|深圳|广州|廣州/i, /(?:^|[^a-z])(?:cn|chn|china)(?=$|[^a-z0-9])/i] },
  { id: 'unknown', label: '未识别', flags: [], names: [] },
];

function assertNodes(nodes: NamedNode[]): void {
  if (!Array.isArray(nodes) || nodes.length > 1000) throw new Error('invalid node list');
  const seen = new Set<string>();
  for (const node of nodes) {
    if (!node || typeof node.id !== 'string' || node.id.length === 0 || node.id.length > 1024 ||
      typeof node.name !== 'string' || node.name.length === 0 || node.name.length > 1024 || seen.has(node.id)) {
      throw new Error('invalid node list');
    }
    seen.add(node.id);
  }
}

function isRegionId(id: string): id is RegionId { return REGIONS.some(region => region.id === id); }

/** Infer only from the name, never from its address or connectivity. */
export function classifyRegion(name: string): RegionId {
  if (typeof name !== 'string' || name.length === 0 || name.length > 1024) return 'unknown';
  // A subscription may append "ID:123" or "node ID=abc" as metadata.
  // That is not evidence for Indonesia and must not conflict with a real
  // region elsewhere in the name. Delimited "ID-01" remains a region hint.
  const normalized = name.normalize('NFKC').replace(/(?:^|[^a-z])(?:node\s*)?id\s*[:=#]\s*[a-z0-9._-]+/gi, ' ');
  let found: RegionId = 'unknown';
  for (const region of REGIONS) {
    if (region.flags.some(flag => normalized.includes(flag)) || region.names.some(pattern => pattern.test(normalized))) {
      if (found !== 'unknown' && found !== region.id) return 'unknown';
      found = region.id;
    }
  }
  return found;
}

/**
 * disabled lists explicit user choices by stable region ID. Unrecognized IDs
 * are rejected; callers must handle migration instead of silently enabling.
 */
export function groupNodes(nodes: NamedNode[], disabled: RegionId[] = []): RegionGroup[] {
  assertNodes(nodes);
  if (!Array.isArray(disabled) || disabled.some(id => !isRegionId(id))) throw new Error('invalid disabled regions');
  const disabledSet = new Set(disabled);
  const membersByRegion = new Map<RegionId, NamedNode[]>();
  for (const node of nodes) {
    const id = classifyRegion(node.name);
    let members = membersByRegion.get(id);
    if (members === undefined) { members = []; membersByRegion.set(id, members); }
    members.push({ id: node.id, name: node.name });
  }
  const groups: RegionGroup[] = [];
  for (const region of REGIONS) {
    const members = membersByRegion.get(region.id);
    if (members !== undefined) groups.push({ id: region.id, label: region.label, enabled: !disabledSet.has(region.id), nodes: members });
  }
  return groups;
}

/** Return a new ordered list of disabled IDs; no node or profile is changed. */
export function setRegionEnabled(disabled: RegionId[], id: RegionId, enabled: boolean): RegionId[] {
  if (!Array.isArray(disabled) || disabled.some(value => !isRegionId(value)) || !isRegionId(id) || typeof enabled !== 'boolean') {
    throw new Error('invalid disabled regions');
  }
  const selected = new Set(disabled);
  if (enabled) selected.delete(id); else selected.add(id);
  return REGIONS.filter(region => selected.has(region.id)).map(region => region.id);
}

/** Only enabled nodes, preserving original order. A disabled group has no fallback. */
export function enabledNodes(nodes: NamedNode[], disabled: RegionId[]): NamedNode[] {
  assertNodes(nodes);
  if (!Array.isArray(disabled) || disabled.some(id => !isRegionId(id))) throw new Error('invalid disabled regions');
  const disabledSet = new Set(disabled);
  return nodes.filter(node => !disabledSet.has(classifyRegion(node.name)))
    .map(node => ({ id: node.id, name: node.name }));
}



/** Expand all disabled region IDs into the complete ordered set of exact
 * profile node names required by the core. Unknown regions are rejected.
 * Duplicate names are ambiguous in the core and therefore rejected, even when
 * their caller-provided IDs differ. Names remain in memory and are not logged. */
export function disabledNodeNames(nodes: NamedNode[], disabled: RegionId[]): string[] {
  assertNodes(nodes);
  if (!Array.isArray(disabled) || disabled.some(id => !isRegionId(id))) throw new Error('invalid disabled regions');
  const names = new Set<string>();
  for (const node of nodes) {
    if (names.has(node.name)) throw new Error('duplicate node name');
    names.add(node.name);
  }
  const selected = new Set(disabled);
  return nodes.filter((node: NamedNode): boolean => selected.has(classifyRegion(node.name)))
    .map((node: NamedNode): string => node.name);
}
