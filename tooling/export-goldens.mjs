// 从真实插件导出 contentVersion / floorRef 金样（只产出 JSON，不拷插件源码）。
// 用法: ST_REMOTE_POC=<path>/st-remote-poc node tooling/export-goldens.mjs
import { writeFileSync, mkdirSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const pluginDir = process.env.ST_REMOTE_POC;
if (!pluginDir) {
  console.error('缺少 ST_REMOTE_POC：请指向 st-remote-poc 插件目录');
  process.exit(1);
}
const displayUrl = pathToFileURL(path.join(pluginDir, 'extension/display.js')).href;
const recoveryUrl = pathToFileURL(path.join(pluginDir, 'extension/recovery.js')).href;

const { digest } = await import(displayUrl);
const { floorRef, matchesFloor } = await import(recoveryUrl);

const outDir = path.join(here, '../packages/st_protocol/test/goldens');
mkdirSync(outDir, { recursive: true });

// ---- contentVersion 金样 ----
const versionCases = [
  ['hello', 'Alice', ''],
  ['', '', ''],
  ['你好，世界', '角色名', ''],
  ['你好😀世界', '角色🌟', ''],
  ['a\nb\tc\r"d"\\e', 'A"B', ''],
  ['control\u0001\u001f', 'x', 'narrator'],
  ['line\u2028sep\u2029', 'y', ''],
  [''.padEnd(10000, '长'), '长名字', ''],
  ['مرحبا بالعالم', 'يوزر', ''],
  ['e\u0301 combining', 'z', 'system'],
  ['lone \ud800 surrogate', 'n', ''],
  ['lone \udc00 surrogate', 'n', ''],
  ['/<script>alert(1)</script>', 'n', ''],
  ['{"json":"string"}', 'name', 'narrator'],
  ['\u0000null byte', 'n', ''],
  ['foo', '角色', 'narrator'],
  ['foo', '角色', 'system'],
  ['foo', '角色', 'assistant'],
  ['foo', null, undefined],
  ['foo', '', undefined],
  ['0', '0', '0'],
  ['😀😀😀😀😀😀😀😀', '😀', '😀'],
  ['xx', 'yy', 'zz'],
  ['  trailing  ', ' ', ' '],
];

const contentVersions = versionCases.map(([mes, name, type]) => ({
  mes,
  name: name ?? null,
  type: type ?? null,
  expected: digest([mes, name ?? '', type ?? '']),
}));

writeFileSync(
  path.join(outDir, 'content_version.json'),
  JSON.stringify(contentVersions, null, 2) + '\n',
);

// ---- floorRef / matchesFloor 金样 ----
const base = { send_date: '2026-12-24 10:00:00', mes: 'hi', name: 'A', swipe_id: 1, is_user: false };
const rowsSets = {
  normal: [base, { ...base, send_date: '2026-12-24 10:00:01', mes: 'yo', is_user: true, swipe_id: 0 }],
  missingDate: [{ ...base, send_date: undefined }],
  emptyDate: [{ ...base, send_date: '   ' }],
  longDate: [{ ...base, send_date: 'x'.repeat(201) }],
  duplicateDate: [base, { ...base, mes: 'second' }],
  system: [{ ...base, is_system: true }],
  badMes: [{ ...base, mes: 123 }],
  negSwipe: [{ ...base, swipe_id: -1 }],
  bigSwipe: [{ ...base, swipe_id: 10001 }],
  defaultSwipe: [{ ...base, swipe_id: undefined }],
  narrator: [{ ...base, extra: { type: 'narrator' } }],
};

const refCases = [];
for (const [name, rows] of Object.entries(rowsSets)) {
  refCases.push({
    name,
    rows,
    index: 0,
    ref: floorRef(rows, 0),
  });
}

// matchesFloor：正常匹配、被篡改、roll 非末楼、delete 用户楼
const normalRows = rowsSets.normal;
const ref0 = floorRef(normalRows, 0);
const matches = [
  { name: 'exact', action: 'edit', ref: { index: 0, ...ref0 }, expected: true },
  { name: 'tampered', action: 'edit', ref: ref0 && { ...ref0, contentVersion: '0'.repeat(14) }, expected: matchesFloor(normalRows, ref0 && { ...ref0, contentVersion: '0'.repeat(14) }, 'edit') },
  { name: 'rollNotLast', action: 'roll', ref: { index: 0, ...ref0 }, expected: matchesFloor(normalRows, { index: 0, ...ref0 }, 'roll') },
  { name: 'deleteUser', action: 'delete', ref: { index: 1, ...floorRef(normalRows, 1) }, expected: matchesFloor(normalRows, { index: 1, ...floorRef(normalRows, 1) }, 'delete') },
  { name: 'nullRef', action: 'edit', ref: null, expected: matchesFloor(normalRows, null, 'edit') },
];

writeFileSync(
  path.join(outDir, 'floor_ref.json'),
  JSON.stringify({ refCases, matches }, null, 2) + '\n',
);

console.log(`written ${contentVersions.length} contentVersion cases, ${refCases.length} floorRef cases, ${matches.length} matchesFloor cases`);
