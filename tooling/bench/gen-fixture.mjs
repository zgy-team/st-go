// 生成可复现的 2000 楼假聊天（M0.5 性能基准用）。
// 用法: node tooling/bench/gen-fixture.mjs [--floors 2000] [--seed 20261224]
// 输出: tooling/bench/fixtures/chat_2000.json
import { mkdirSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const args = Object.fromEntries(
  process.argv.slice(2).join(' ').split('--').filter(Boolean).map((s) => {
    const [k, ...v] = s.trim().split(' ');
    return [k, v.join(' ') || 'true'];
  }),
);
const floors = Number(args.floors ?? 2000);
const seed = Number(args.seed ?? 20261224);

function mulberry32(a) {
  return function () {
    a |= 0; a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
const rnd = mulberry32(seed);
const pick = (arr) => arr[Math.floor(rnd() * arr.length)];
const words = ['灯火', '巷子', '风声', '茶', '旧信', '夜雨', '车站', '棋局', '回声', '海面', '名字', '影子', '钟楼', '窗', '雪', '纸船', '归途', '低语'];

const prose = (n) => Array.from({ length: n }, () => pick(words)).join('');

function paragraph() {
  const kind = rnd();
  if (kind < 0.45) {
    return `${prose(18)}，${prose(14)}。\n\n${prose(20)}「${prose(6)}」${prose(10)}。`;
  }
  if (kind < 0.6) {
    return `**${prose(4)}**\n\n- ${prose(6)}\n- ${prose(8)}\n- ${prose(5)}\n\n> ${prose(12)}`;
  }
  if (kind < 0.72) {
    return '```js\nfunction main() {\n  const a = [1, 2, 3].map((x) => x * 2);\n  return a.join(",");\n}\n```\n\n' + prose(10);
  }
  if (kind < 0.8) {
    return '| 项目 | 值 |\n|---|---|\n| 一 | ' + prose(3) + ' |\n| 二 | ' + prose(3) + ' |\n\n' + prose(8);
  }
  if (kind < 0.88) {
    return `$$\\int_0^\\infty e^{-x^2} dx = \\frac{\\sqrt{\\pi}}{2}$$\n\n${prose(12)}`;
  }
  if (kind < 0.94) {
    return `<div class="card"><b>${prose(4)}</b><span style="color:#c33">${prose(6)}</span></div>`;
  }
  return `${prose(30)}。\n\n` + `${prose(25)}；${prose(18)}（${prose(4)}）。`;
}

const messages = [];
let date = Date.parse('2026-01-01T00:00:00Z');
for (let i = 0; i < floors; i++) {
  const isUser = i % 2 === 0;
  const extra = {};
  if (i % 50 === 7) extra.type = 'narrator';
  if (i % 40 === 13) {
    extra.bbiImage = { '0': { status: 'ready', path: `/user/images/chars/demo_${i}.png` } };
  }
  let mes;
  if (i % 500 === 499) mes = prose(3000) + '\n\n' + '长段落 '.repeat(2400);
  else mes = paragraph() + '\n\n' + paragraph() + '\n\n' + paragraph();
  messages.push({
    name: isUser ? '你' : '角色',
    is_user: isUser,
    send_date: new Date(date + i * 60000).toISOString(),
    mes,
    swipe_id: i % 3 === 0 ? 1 : 0,
    extra,
  });
}

const out = { meta: { floors, seed, generatedAt: new Date().toISOString() }, messages };
const dir = path.join(here, 'fixtures');
mkdirSync(dir, { recursive: true });
const file = path.join(dir, `chat_${floors}.json`);
writeFileSync(file, JSON.stringify(out));
const bytes = Buffer.byteLength(JSON.stringify(out));
console.log(`written ${file} (${byteSize(bytes)})`);
function byteSize(b) {
  return b > 1e6 ? (b / 1e6).toFixed(2) + ' MB' : (b / 1e3).toFixed(1) + ' KB';
}
