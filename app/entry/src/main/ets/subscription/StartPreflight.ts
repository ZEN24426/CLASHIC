/** Fixed stages written by the core's offline start preflight. They say where
 * start preparation stopped and never carry a name, URL, path or payload. */
export const START_PREFLIGHT_OK = 0;
export const START_PREFLIGHT_INPUT = 1;
export const START_PREFLIGHT_PROFILE = 2;
export const START_PREFLIGHT_DNS = 3;
export const START_PREFLIGHT_DOCUMENT = 4;
export const START_PREFLIGHT_STRUCTURE = 5;
export const START_PREFLIGHT_RULES = 6;

/** A DNS rejection reports START_PREFLIGHT_DNS_SHIFT plus the restricted DNS
 * issue, giving 11..19. Issue 2 ("no DNS section") is accepted by the plan and
 * therefore never appears. */
export const START_PREFLIGHT_DNS_SHIFT = 10;

/** DNS server form bits, mirroring the core's classification. */
export const DNS_FORM_IPV4 = 1;
export const DNS_FORM_IPV6 = 2;
export const DNS_FORM_HOSTNAME = 4;
export const DNS_FORM_DOT = 8;
export const DNS_FORM_DOH = 16;
export const DNS_FORM_OTHER = 32;

/** Fixed fake-ip-filter cause bits, mirroring the core's classification. They
 * are only reported with a filter rejection and carry no pattern or count. */
export const DNS_FILTER_CAUSE_MODE = 1;
export const DNS_FILTER_CAUSE_NOT_LIST = 2;
export const DNS_FILTER_CAUSE_TOO_MANY = 4;
export const DNS_FILTER_CAUSE_ENTRY_FORM = 8;
export const DNS_FILTER_CAUSE_DUPLICATE = 16;
export const DNS_FILTER_CAUSE_GEOSITE = 32;
export const DNS_FILTER_CAUSE_RULE_SET = 64;
export const DNS_FILTER_CAUSE_GEOSITE_PRIVATE = 128;
export const DNS_FILTER_CAUSE_ADDRESS = 256;

/** Fixed nameserver-policy cause bits; zero outside a policy rejection. */
export const DNS_POLICY_CAUSE_SHAPE = 1;
export const DNS_POLICY_CAUSE_GEOSITE = 2;
export const DNS_POLICY_CAUSE_RULE_SET = 4;
export const DNS_POLICY_CAUSE_WILDCARD = 8;
export const DNS_POLICY_CAUSE_KEY_FORM = 16;
export const DNS_POLICY_CAUSE_SERVER_FORM = 32;
export const DNS_POLICY_CAUSE_DUPLICATE = 64;

/** Fixed stage-four key classes; the low byte carries the network issue. */
export const TOP_CAUSE_PROFILE_ABSENT = 256;
export const TOP_CAUSE_PROFILE_BAD = 512;
export const TOP_CAUSE_SNIFFER_BAD = 1024;
export const TOP_CAUSE_IPV6 = 2048;
export const TOP_CAUSE_UNKNOWN_KEY = 4096;
export const TOP_CAUSE_TUN_DISABLED = 8192;
export const TOP_CAUSE_TUN_OTHER = 16384;
export const TOP_CAUSE_EXPERIMENTAL_DISABLED = 32768;
export const TOP_CAUSE_EXPERIMENTAL_OTHER = 65536;
export const TOP_CAUSE_NTP_DISABLED = 131072;
export const TOP_CAUSE_NTP_OTHER = 262144;
export const TOP_CAUSE_GEO = 524288;
export const TOP_CAUSE_LOG_PERFORMANCE = 1048576;
export const TOP_CAUSE_INTERFACE_ROUTING = 2097152;
export const TOP_CAUSE_HOSTS = 4194304;

export interface StartPreflightResult { stage: number; dnsForms: number; filterCause: number; policyCause: number; topCause: number; }
export interface StartPreflightReport { passed: boolean; message: string; }

/** Fixed names for the DNS form bits a rejection reported. IPv4 is the
 * accepted baseline and is only mentioned when nothing else appears. */
export function dnsFormSummary(forms: number): string {
  if (!Number.isSafeInteger(forms) || forms <= 0 || (forms & ~63) !== 0) return '';
  const parts: string[] = [];
  if (forms & DNS_FORM_DOH) parts.push('DoH');
  if (forms & DNS_FORM_DOT) parts.push('DoT');
  if (forms & DNS_FORM_HOSTNAME) parts.push('域名');
  if (forms & DNS_FORM_IPV6) parts.push('IPv6');
  if (forms & DNS_FORM_OTHER) parts.push('其他');
  if (parts.length === 0) return '';
  return '（检测到：' + parts.join('、') + '）';
}

/** Fixed names for the filter cause bits a rejection reported. */
export function dnsFilterCauseSummary(cause: number): string {
  if (!Number.isSafeInteger(cause) || cause <= 0 || (cause & ~511) !== 0) return '';
  const parts: string[] = [];
  if (cause & DNS_FILTER_CAUSE_MODE) parts.push('过滤模式');
  if (cause & DNS_FILTER_CAUSE_NOT_LIST) parts.push('非列表');
  if (cause & DNS_FILTER_CAUSE_TOO_MANY) parts.push('条目过多');
  if (cause & DNS_FILTER_CAUSE_ENTRY_FORM) parts.push('条目形式');
  if (cause & DNS_FILTER_CAUSE_DUPLICATE) parts.push('重复条目');
  if (cause & DNS_FILTER_CAUSE_GEOSITE_PRIVATE) parts.push('geosite:private');
  else if (cause & DNS_FILTER_CAUSE_GEOSITE) parts.push('geosite 条目');
  if (cause & DNS_FILTER_CAUSE_RULE_SET) parts.push('rule-set 条目');
  if (cause & DNS_FILTER_CAUSE_ADDRESS) parts.push('地址条目');
  if (parts.length === 0) return '';
  return '（原因：' + parts.join('、') + '）';
}

/** Fixed text for each stage. Every message is a constant: nothing derived
 * from the configuration may appear here. */
export function dnsPolicyCauseSummary(cause: number): string {
  if (!Number.isSafeInteger(cause) || cause <= 0 || (cause & ~127) !== 0) return '';
  const parts: string[] = [];
  if (cause & DNS_POLICY_CAUSE_SHAPE) parts.push('键值形状');
  if (cause & DNS_POLICY_CAUSE_GEOSITE) parts.push('geosite 键');
  if (cause & DNS_POLICY_CAUSE_RULE_SET) parts.push('rule-set 键');
  if (cause & DNS_POLICY_CAUSE_WILDCARD) parts.push('通配符键');
  if (cause & DNS_POLICY_CAUSE_KEY_FORM) parts.push('键形式');
  if (cause & DNS_POLICY_CAUSE_SERVER_FORM) parts.push('服务器形式');
  if (cause & DNS_POLICY_CAUSE_DUPLICATE) parts.push('重复键');
  if (parts.length === 0) return '';
  return '（原因：' + parts.join('、') + '）';
}

export function topLevelCauseSummary(cause: number): string {
  if (!Number.isSafeInteger(cause) || cause < 0 || (cause & ~8388607) !== 0) return '';
  const parts: string[] = [];
  const networkLabels: string[] = ['无效', 'DNS 特性', 'ECH', 'Realm', '监听设置', '模式', 'IPv6'];
  const network: number = cause & 255;
  if (network >= 1 && network <= networkLabels.length) parts.push('网络特性：' + networkLabels[network - 1]);
  if (cause & TOP_CAUSE_PROFILE_ABSENT) parts.push('缺少 profile 段');
  if (cause & TOP_CAUSE_PROFILE_BAD) parts.push('profile 值不受支持');
  if (cause & TOP_CAUSE_SNIFFER_BAD) parts.push('sniffer 已启用');
  if (cause & TOP_CAUSE_IPV6) parts.push('IPv6');
  if (cause & TOP_CAUSE_UNKNOWN_KEY) parts.push('未知顶层键');
  if (cause & TOP_CAUSE_TUN_DISABLED) parts.push('tun 已禁用');
  if (cause & TOP_CAUSE_TUN_OTHER) parts.push('tun 已启用');
  if (cause & TOP_CAUSE_EXPERIMENTAL_DISABLED) parts.push('experimental 已禁用');
  if (cause & TOP_CAUSE_EXPERIMENTAL_OTHER) parts.push('experimental 已启用');
  if (cause & TOP_CAUSE_NTP_DISABLED) parts.push('ntp 已禁用');
  if (cause & TOP_CAUSE_NTP_OTHER) parts.push('ntp 已启用');
  if (cause & TOP_CAUSE_GEO) parts.push('geo 数据设置');
  if (cause & TOP_CAUSE_LOG_PERFORMANCE) parts.push('日志与性能设置');
  if (cause & TOP_CAUSE_INTERFACE_ROUTING) parts.push('接口与路由设置');
  if (cause & TOP_CAUSE_HOSTS) parts.push('hosts 覆盖')
  if (parts.length === 0) return '';
  return '（原因：' + parts.join('、') + '）';
}

export const IGNORED_PROFILE_PERSISTENCE = 65536;
export const IGNORED_SNIFFER = 131072;
export const IGNORED_LOG_PERFORMANCE = 262144;

/** Fixed names for accepted-but-ignored settings disclosed on success. */
export function ignoredOptionSummary(cause: number): string {
  if (!Number.isSafeInteger(cause) || cause <= 0 || (cause & ~458752) !== 0) return '';
  const parts: string[] = [];
  if (cause & IGNORED_PROFILE_PERSISTENCE) parts.push('profile 持久化');
  if (cause & IGNORED_SNIFFER) parts.push('sniffer');
  if (cause & IGNORED_LOG_PERFORMANCE) parts.push('日志与性能设置');
  if (parts.length === 0) return '';
  return '（已忽略：' + parts.join('、') + '）';
}

export function startPreflightMessage(stage: number, dnsForms: number = 0, filterCause: number = 0, policyCause: number = 0, topCause: number = 0): string {
  switch (stage) {
    case START_PREFLIGHT_OK: return '启动前置检查通过：尚未联网，也没有建立 VPN。' + ignoredOptionSummary(topCause);
    case START_PREFLIGHT_INPUT: return '启动前置检查：配置无法解析或超出大小限制。';
    case START_PREFLIGHT_PROFILE: return '启动前置检查被监听策略拒绝：需开启「仅 VPN 模式」，或存在无法移除的监听项。';
    case START_PREFLIGHT_DNS: return '启动前置检查被 DNS 配置拒绝。';
    case START_PREFLIGHT_DNS_SHIFT + 1: return '启动前置检查：DNS 段落无法解析。';
    case START_PREFLIGHT_DNS_SHIFT + 3: return '启动前置检查：DNS 段落包含受限子集之外的字段。';
    case START_PREFLIGHT_DNS_SHIFT + 4: return '启动前置检查：DNS enhanced-mode 不受支持。';
    case START_PREFLIGHT_DNS_SHIFT + 5: return '启动前置检查：DNS 缺少必须显式给出的选项。';
    case START_PREFLIGHT_DNS_SHIFT + 6: return '启动前置检查：fake-ip 范围不受支持。';
    case START_PREFLIGHT_DNS_SHIFT + 7: return '启动前置检查：DNS 服务器地址形式不受支持。' + dnsFormSummary(dnsForms);
    case START_PREFLIGHT_DNS_SHIFT + 8: return '启动前置检查：fake-ip 过滤配置不受支持。' + dnsFilterCauseSummary(filterCause);
    case START_PREFLIGHT_DNS_SHIFT + 9: return '启动前置检查：nameserver-policy 配置不受支持。' + dnsPolicyCauseSummary(policyCause);
    case START_PREFLIGHT_DOCUMENT: return '启动前置检查：存在受限子集之外的顶层键或网络特性。' + topLevelCauseSummary(topCause);
    case START_PREFLIGHT_STRUCTURE: return '启动前置检查：节点、策略组或规则 provider 声明不在受支持子集内。';
    case START_PREFLIGHT_RULES: return '启动前置检查：规则语法、绑定或末尾 MATCH 不满足要求。';
    default: return '启动前置检查返回未知结果。';
  }
}

/** Guards a stage read from the bridge before any message is built from it. */
export function isValidStartPreflightStage(stage: number): boolean {
  if (!Number.isSafeInteger(stage)) return false;
  if (stage >= START_PREFLIGHT_OK && stage <= START_PREFLIGHT_RULES) return true;
  // 10 + the accepted "no DNS section" issue must never be reported as a
  // failure, so it is deliberately outside this range.
  return stage >= START_PREFLIGHT_DNS_SHIFT + 1 && stage <= START_PREFLIGHT_DNS_SHIFT + 9 && stage !== START_PREFLIGHT_DNS_SHIFT + 2;
}

export function startPreflightReport(result: StartPreflightResult | undefined, approved: boolean): StartPreflightReport {
  if (!result || !isValidStartPreflightStage(result.stage)) {
    return { passed: false, message: '启动前置检查返回未知结果。' };
  }
  let message: string;
  if (result.stage === START_PREFLIGHT_PROFILE) {
    message = approved ? '仅 VPN 模式已开启，但配置的监听设置无法停用。请修正配置并重新导入。' :
      '当前配置未通过监听策略检查。请开启「仅 VPN 模式」后重试。';
  } else {
    const suffix = approved ? '（仅 VPN 模式已开启）' : '（仅 VPN 模式未开启）';
    message = startPreflightMessage(result.stage, result.dnsForms, result.filterCause, result.policyCause, result.topCause) + suffix;
  }
  return { passed: result.stage === START_PREFLIGHT_OK, message };
}
