import test from 'node:test';
import assert from 'node:assert/strict';
import { classifyRegion, groupNodes, setRegionEnabled, enabledNodes, disabledNodeNames } from '../../entry/src/main/ets/subscription/RegionGroups.ts';

test('recognizes Chinese, English, flags, numbers and full-width forms', () => {
  const cases = [
    ['香港 01', 'hk'], ['🇭🇰 HK01', 'hk'], ['Hong Kong - premium', 'hk'], ['ＨＫ０２', 'hk'],
    ['🇹🇼 臺灣-03', 'tw'], ['台北01', 'tw'], ['日本东京 02', 'jp'], ['Tokyo01', 'jp'],
    ['新加坡 01', 'sg'], ['SG-02', 'sg'], ['韩国 首尔', 'kr'], ['🇺🇸 Los Angeles 03', 'us'],
    ['美西 03', 'us'], ['Canada Vancouver', 'ca'], ['英国伦敦', 'uk'], ['法兰克福', 'de'],
    ['法国巴黎', 'fr'], ['Netherlands', 'nl'], ['澳洲悉尼', 'au'], ['印度孟买', 'in'],
    ['印尼雅加达', 'id'], ['印度尼西亚 01', 'id'], ['俄罗斯', 'ru'], ['土耳其', 'tr'],
    ['越南', 'vn'], ['马来西亚', 'my'], ['泰国', 'th'], ['菲律宾', 'ph'], ['澳门', 'mo'],
    ['中国大陆-深圳', 'cn'], ['HK-01 CN2', 'hk'], ['IN01', 'in'],
    ['JP-01 node ID:123', 'jp'], ['🇭🇰 香港 节点ID=42', 'hk']
  ];
  for (const [input, expected] of cases) assert.equal(classifyRegion(input), expected, input);
});

test('ambiguous or generic text stays unclassified', () => {
  for (const input of ['', '高倍率专线', 'premium backup', 'custom', 'trust', 'CN2',
    '新平台', '🇭🇰 美国中转', 'Tokyo Singapore', 'Hong Kong 🇹🇼', 'chongkong', 'node ID:123']) {
    assert.equal(classifyRegion(input), 'unknown', input);
  }
});

test('groups by stable region, preserves node order and assigns unknown', () => {
  const input = [
    { id: 'a', name: 'SG-01' }, { id: 'b', name: '香港02' }, { id: 'c', name: '🇸🇬 03' },
    { id: 'd', name: '未标注' }, { id: 'e', name: '香港-美国' }
  ];
  const groups = groupNodes(input, ['sg']);
  assert.deepEqual(groups.map(g => [g.id, g.enabled, g.nodes.map(n => n.id)]), [
    ['hk', true, ['b']], ['sg', false, ['a', 'c']], ['unknown', true, ['d', 'e']]
  ]);
  groups[0].nodes[0].name = 'changed';
  assert.equal(input[1].name, '香港02');
});

test('disabling only removes members of that region without fallback and re-enables correctly', () => {
  const nodes = [{ id: 'x', name: '🇭🇰 HK01' }, { id: 'y', name: 'SG01' }, { id: 'z', name: 'not marked' }];
  let disabled = setRegionEnabled([], 'hk', false);
  assert.deepEqual(disabled, ['hk']);
  disabled = setRegionEnabled(disabled, 'unknown', false);
  assert.deepEqual(enabledNodes(nodes, disabled).map(n => n.id), ['y']);
  assert.deepEqual(enabledNodes([{ id: 'x', name: 'HK01' }], disabled), []);
  disabled = setRegionEnabled(disabled, 'hk', true);
  assert.deepEqual(enabledNodes(nodes, disabled).map(n => n.id), ['x', 'y']);
  assert.deepEqual(setRegionEnabled(disabled, 'unknown', true), []);
});

test('rejects invalid IDs, duplicate nodes and oversized lists without leaking names in errors', () => {
  assert.throws(() => groupNodes([{ id: 'x', name: 'private name' }, { id: 'x', name: 'private name' }]), { message: 'invalid node list' });
  assert.throws(() => groupNodes([{ id: '', name: 'n' }]), { message: 'invalid node list' });
  assert.throws(() => groupNodes(Array.from({length: 1001}, (_, i) => ({id: String(i), name:'n'}))), { message: 'invalid node list' });
  assert.throws(() => enabledNodes([], ['unrecognized']), { message: 'invalid disabled regions' });
  assert.throws(() => setRegionEnabled([], 'unrecognized', false), { message: 'invalid disabled regions' });
});

test('expands all disabled groups to ordered exact names and rejects ambiguity', () => {
 const nodes=[{id:'a',name:'香港 01'},{id:'b',name:'日本 01'},{id:'c',name:'未知'},{id:'d',name:'香港 02'}];
 assert.deepEqual(disabledNodeNames(nodes,['hk','unknown']),['香港 01','未知','香港 02']);
 assert.deepEqual(disabledNodeNames(nodes,['jp']),['日本 01']);
 assert.deepEqual(disabledNodeNames(nodes,[]),[]);
 assert.deepEqual(disabledNodeNames([],['hk']),[]);
 assert.throws(()=>disabledNodeNames(nodes,['bad']));
 assert.throws(()=>disabledNodeNames([{id:'x',name:'香港'},{id:'y',name:'香港'}],['hk']));
});
