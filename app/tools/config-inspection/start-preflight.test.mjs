import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  DNS_FORM_DOH,
  DNS_FORM_DOT,
  DNS_FORM_HOSTNAME,
  DNS_FORM_IPV4,
  DNS_FORM_IPV6,
  DNS_FORM_OTHER,
  DNS_FILTER_CAUSE_DUPLICATE,
  DNS_FILTER_CAUSE_ENTRY_FORM,
  DNS_FILTER_CAUSE_MODE,
  DNS_FILTER_CAUSE_NOT_LIST,
  DNS_FILTER_CAUSE_GEOSITE,
  DNS_FILTER_CAUSE_GEOSITE_PRIVATE,
  DNS_FILTER_CAUSE_RULE_SET,
  DNS_FILTER_CAUSE_ADDRESS,
  DNS_FILTER_CAUSE_TOO_MANY,
  DNS_POLICY_CAUSE_DUPLICATE,
  DNS_POLICY_CAUSE_GEOSITE,
  DNS_POLICY_CAUSE_KEY_FORM,
  DNS_POLICY_CAUSE_RULE_SET,
  DNS_POLICY_CAUSE_SERVER_FORM,
  DNS_POLICY_CAUSE_SHAPE,
  DNS_POLICY_CAUSE_WILDCARD,
  TOP_CAUSE_PROFILE_ABSENT,
  TOP_CAUSE_PROFILE_BAD,
  TOP_CAUSE_SNIFFER_BAD,
  TOP_CAUSE_UNKNOWN_KEY,
  TOP_CAUSE_TUN_DISABLED,
  TOP_CAUSE_LOG_PERFORMANCE,
  IGNORED_PROFILE_PERSISTENCE,
  IGNORED_SNIFFER,
  IGNORED_LOG_PERFORMANCE,
  START_PREFLIGHT_DNS_SHIFT,
  START_PREFLIGHT_OK,
  START_PREFLIGHT_PROFILE,
  START_PREFLIGHT_RULES,
  dnsFilterCauseSummary,
  dnsFormSummary,
  dnsPolicyCauseSummary,
  ignoredOptionSummary,
  topLevelCauseSummary,
  isValidStartPreflightStage,
  startPreflightMessage,
  startPreflightReport,
} from '../../entry/src/main/ets/subscription/StartPreflight.ts';

const DNS_SERVER_STAGE = START_PREFLIGHT_DNS_SHIFT + 7;

function allStages() {
  const stages = [];
  for (let stage = START_PREFLIGHT_OK; stage <= START_PREFLIGHT_RULES; stage++) stages.push(stage);
  for (let issue = 1; issue <= 9; issue++) {
    if (issue !== 2) stages.push(START_PREFLIGHT_DNS_SHIFT + issue); // issue 2 is accepted, never reported
  }
  return stages;
}

test('every reportable stage has its own constant message', () => {
  const seen = new Set();
  for (const stage of allStages()) {
    const message = startPreflightMessage(stage);
    assert.equal(typeof message, 'string');
    assert.ok(message.length > 0, `stage ${stage} has no message`);
    assert.equal(seen.has(message), false, `stage ${stage} reuses another message`);
    seen.add(message);
  }
  assert.equal(seen.size, allStages().length);
});

test('stages outside the reportable set fall back to a fixed message', () => {
  for (const stage of [-1, 7, 8, 9, 10, START_PREFLIGHT_DNS_SHIFT + 2, 20, 99, NaN, 1.5, Infinity]) {
    assert.match(startPreflightMessage(stage), /未知结果/, `stage ${stage}`);
  }
});

test('only reportable stages are accepted from the bridge', () => {
  for (const stage of allStages()) {
    assert.equal(isValidStartPreflightStage(stage), true, `stage ${stage}`);
  }
  for (const stage of [-1, 7, 8, 9, 10, START_PREFLIGHT_DNS_SHIFT + 2, 20, 256, NaN, 1.5, Infinity, undefined, null]) {
    assert.equal(isValidStartPreflightStage(stage), false, String(stage));
  }
});

test('listener rejection distinguishes consent required from settings the current mode could not stop', () => {
  const result = { stage: START_PREFLIGHT_PROFILE, dnsForms: 0, filterCause: 0, policyCause: 0, topCause: 0 };
  const disabled = startPreflightReport(result, false);
  assert.equal(disabled.passed, false);
  assert.match(disabled.message, /请开启「仅 VPN 模式」后重试/);
  const enabled = startPreflightReport(result, true);
  assert.equal(enabled.passed, false);
  assert.match(enabled.message, /配置的监听设置无法停用/);
});

test('connection preflight admits only a recognized passing result', () => {
  const result = { stage: START_PREFLIGHT_OK, dnsForms: 0, filterCause: 0, policyCause: 0, topCause: 0 };
  assert.equal(startPreflightReport(result, true).passed, true);
  assert.equal(startPreflightReport({ ...result, stage: START_PREFLIGHT_RULES }, true).passed, false);
  for (const unexpected of [undefined, null, { ...result, stage: 7 }, { ...result, stage: '0' }]) {
    assert.equal(startPreflightReport(unexpected, true).passed, false);
  }
});

test('the DNS server rejection names the forms it detected, without content', () => {
  const message = startPreflightMessage(DNS_SERVER_STAGE, DNS_FORM_DOH | DNS_FORM_IPV4);
  assert.match(message, /DNS 服务器地址形式不受支持/);
  assert.match(message, /（检测到：DoH）/); // IPv4 is the accepted baseline and stays implicit
  for (const form of [DNS_FORM_DOT, DNS_FORM_HOSTNAME, DNS_FORM_IPV6, DNS_FORM_OTHER]) {
    assert.match(startPreflightMessage(DNS_SERVER_STAGE, form | DNS_FORM_IPV4), /（检测到：.*）/, String(form));
  }
  assert.match(startPreflightMessage(DNS_SERVER_STAGE, DNS_FORM_DOH | DNS_FORM_DOT), /DoH、DoT/);
});

test('a rejection without a useful form bit, or any other stage, adds no suffix', () => {
  assert.equal(startPreflightMessage(DNS_SERVER_STAGE, 0), startPreflightMessage(DNS_SERVER_STAGE));
  assert.equal(dnsFormSummary(DNS_FORM_IPV4), '');
  for (const forms of [-1, 64, 128, NaN, 1.5, Infinity]) {
    assert.equal(dnsFormSummary(forms), '', String(forms));
  }
  for (const stage of [START_PREFLIGHT_OK, START_PREFLIGHT_RULES, START_PREFLIGHT_DNS_SHIFT + 3]) {
    assert.doesNotMatch(startPreflightMessage(stage, DNS_FORM_DOH), /检测到/, `stage ${stage}`);
  }
});
test('the fake-ip filter rejection names the cause bits it detected, without content', () => {
  const stage = START_PREFLIGHT_DNS_SHIFT + 8;
  assert.match(startPreflightMessage(stage, 0, DNS_FILTER_CAUSE_MODE), /（原因：过滤模式）/);
  assert.match(startPreflightMessage(stage, 0, DNS_FILTER_CAUSE_ENTRY_FORM | DNS_FILTER_CAUSE_DUPLICATE), /条目形式、重复条目/);
  assert.equal(dnsFilterCauseSummary(DNS_FILTER_CAUSE_TOO_MANY | DNS_FILTER_CAUSE_NOT_LIST), '（原因：非列表、条目过多）');
  assert.equal(dnsFilterCauseSummary(DNS_FILTER_CAUSE_ENTRY_FORM), '（原因：条目形式）');
  assert.equal(dnsFilterCauseSummary(DNS_FILTER_CAUSE_GEOSITE), '（原因：geosite 条目）');
  assert.equal(dnsFilterCauseSummary(DNS_FILTER_CAUSE_RULE_SET), '（原因：rule-set 条目）');
  assert.equal(dnsFilterCauseSummary(DNS_FILTER_CAUSE_GEOSITE | DNS_FILTER_CAUSE_GEOSITE_PRIVATE), '（原因：geosite:private）');
  assert.equal(dnsFilterCauseSummary(DNS_FILTER_CAUSE_ADDRESS), '（原因：地址条目）');
  for (const cause of [0, -1, 512, 1024, NaN, 1.5, Infinity]) {
    assert.equal(dnsFilterCauseSummary(cause), '', String(cause));
  }
  for (const stage of [START_PREFLIGHT_OK, START_PREFLIGHT_RULES, START_PREFLIGHT_DNS_SHIFT + 7]) {
    assert.doesNotMatch(startPreflightMessage(stage, 0, DNS_FILTER_CAUSE_MODE), /原因/, `stage ${stage}`);
  }
});

test('the nameserver-policy rejection names the cause bits it detected, without content', () => {
  const stage = START_PREFLIGHT_DNS_SHIFT + 9;
  assert.match(startPreflightMessage(stage, 0, 0, DNS_POLICY_CAUSE_GEOSITE), /（原因：geosite 键）/);
  assert.match(startPreflightMessage(stage, 0, 0, DNS_POLICY_CAUSE_WILDCARD | DNS_POLICY_CAUSE_SERVER_FORM), /通配符键、服务器形式/);
  assert.equal(dnsPolicyCauseSummary(DNS_POLICY_CAUSE_RULE_SET | DNS_POLICY_CAUSE_KEY_FORM), '（原因：rule-set 键、键形式）');
  assert.equal(dnsPolicyCauseSummary(DNS_POLICY_CAUSE_SHAPE), '（原因：键值形状）');
  assert.equal(dnsPolicyCauseSummary(DNS_POLICY_CAUSE_DUPLICATE), '（原因：重复键）');
  for (const cause of [0, -1, 128, 256, NaN, 1.5, Infinity]) {
    assert.equal(dnsPolicyCauseSummary(cause), '', String(cause));
  }
  assert.doesNotMatch(startPreflightMessage(START_PREFLIGHT_DNS_SHIFT + 8, 0, 0, DNS_POLICY_CAUSE_GEOSITE), /原因/);
  assert.doesNotMatch(startPreflightMessage(stage, 0, DNS_FILTER_CAUSE_MODE, 0), /原因/);
});

test('the top-level rejection names the fixed network issue or key class', () => {
  const stage = 4;
  assert.match(startPreflightMessage(stage, 0, 0, 0, TOP_CAUSE_UNKNOWN_KEY), /（原因：未知顶层键）/);
  assert.equal(topLevelCauseSummary(TOP_CAUSE_PROFILE_ABSENT | TOP_CAUSE_SNIFFER_BAD), '（原因：缺少 profile 段、sniffer 已启用）');
  assert.equal(topLevelCauseSummary(TOP_CAUSE_PROFILE_BAD | TOP_CAUSE_TUN_DISABLED), '（原因：profile 值不受支持、tun 已禁用）');
  assert.equal(topLevelCauseSummary(TOP_CAUSE_LOG_PERFORMANCE), '（原因：日志与性能设置）');
  assert.equal(topLevelCauseSummary(1), '（原因：网络特性：无效）');
  assert.equal(topLevelCauseSummary(5 | TOP_CAUSE_UNKNOWN_KEY), '（原因：网络特性：监听设置、未知顶层键）');
  assert.equal(topLevelCauseSummary(0), '');
  for (const cause of [-1, 8388608, 16777216, NaN, 1.5, Infinity]) {
    assert.equal(topLevelCauseSummary(cause), '', String(cause));
  }
  assert.doesNotMatch(startPreflightMessage(START_PREFLIGHT_OK, 0, 0, 0, TOP_CAUSE_UNKNOWN_KEY), /原因/);
});

test('a passing preflight discloses accepted-but-ignored settings', () => {
  assert.equal(ignoredOptionSummary(IGNORED_PROFILE_PERSISTENCE | IGNORED_SNIFFER), '（已忽略：profile 持久化、sniffer）');
  assert.equal(ignoredOptionSummary(IGNORED_LOG_PERFORMANCE), '（已忽略：日志与性能设置）');
  assert.equal(ignoredOptionSummary(0), '');
  for (const cause of [-1, 524288, 1048576, NaN, 1.5, Infinity]) {
    assert.equal(ignoredOptionSummary(cause), '', String(cause));
  }
  assert.match(startPreflightMessage(START_PREFLIGHT_OK, 0, 0, 0, IGNORED_SNIFFER), /（已忽略：sniffer）/);
  assert.doesNotMatch(startPreflightMessage(START_PREFLIGHT_DNS_SHIFT + 8, 0, 0, 0, IGNORED_SNIFFER), /已忽略/);
});
