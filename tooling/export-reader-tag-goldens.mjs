// 从固定版本的 st-remote JS 实现生成正文标签跨语言金样。
// 用法：
//   ST_REMOTE_READER_TAGS_JS=../st-remote/st-remote-poc/extension/reader-tags.js \
//     node tooling/export-reader-tag-goldens.mjs
// 可选参数为输出 JSON 路径，默认写入 st_render_assets 的金样文件。
import {writeFileSync} from 'node:fs';
import {dirname, resolve} from 'node:path';
import {fileURLToPath, pathToFileURL} from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const jsPath = resolve(
  process.env.ST_REMOTE_READER_TAGS_JS ??
    resolve(root, '../st-remote/st-remote-poc/extension/reader-tags.js'),
);
const outPath =
  process.argv[2] ??
  resolve(root, 'packages/st_render_assets/test/goldens/st_remote_0_1_23_reader_tags.json');
const mod = await import(pathToFileURL(jsPath).href);
const {inspectReaderText, projectReaderText, unwrapReaderTags} = mod;

const d = ['content'];
const multi = ['content', 'game', 'maintext'];
const custom = ['story-body', 'scene:text'];
const adjacent = ['story-body', 'aside'];

const cases = [
  {name: 'issue_broken_child', raw: '<content>明确正文<game>未闭合子段</content><maintext>下一段</maintext>', tags: multi},
  {name: 'issue_inline_example', raw: '示例 `<content>伪正文</content>`', tags: multi},
  {name: 'issue_code_fence_example', raw: '示例\n```xml\n<content>伪正文</content>\n```', tags: multi},
  {name: 'issue_escaped_example', raw: '\\<content>伪正文</content>', tags: multi},
  {name: 'issue_long_fence_example', raw: '````md\n```\n<content>伪正文</content>\n````', tags: multi},
  {name: 'issue_mixed_example_and_real', raw: '示例 `<content>伪正文</content>`\n<maintext>真实正文</maintext>', tags: multi},
  {name: 'issue_normal_nested', raw: '<think>隐藏思考</think><content>明确正文<game>有效子段</game></content><maintext>下一段</maintext>', tags: multi},
  {name: 'issue_unclosed_body', raw: '<content>未闭合正文', tags: multi},
  {name: 'issue_hidden_example', raw: '<think>隐藏思考<content>伪正文</content>', tags: multi},
  {name: 'reference_prex_scaffold', raw: 'EXTRA<prex>secret<content>decoy</content></prex>\n<content key=">">##正文<think>internal</think><p>safe</p></content>TAIL', tags: d},
  {name: 'reference_tilde_fence_example', raw: '~~~\n<content>example</content>\n~~~', tags: d},
  {name: 'reference_comment_example', raw: '<!-- <content>example</content> -->', tags: d},
  {name: 'reference_script_example', raw: '<script>"<content>example</content>"</script>', tags: d},
  {name: 'reference_style_example', raw: '<style>.x:before{content:"<content>example</content>"}</style>', tags: d},
  {name: 'reference_custom_style_body', raw: '<story-body><style>.x{color:red}</style>body</story-body>', tags: custom},
  {name: 'reference_adjacent_body_tags', raw: '<story-body>第一段</story-body><aside>第二段</aside>', tags: adjacent},
  {name: 'reference_nested_custom_body', raw: '<story-body>前<aside>中</aside>后</story-body>', tags: adjacent},
  {
    name: 'reference_long_fence_nested',
    raw: [
      '````markdown', '```', '<game>FAKE_FENCE</game>', '```', '````',
      '文字 `` ` <content>FAKE_INLINE</content> ` ``',
      '\\<maintext>FAKE_ESCAPED</maintext>',
      '&lt;maintext&gt;FAKE_ENTITY&lt;/maintext&gt;',
      '<thinking>HIDDEN<think><game>FAKE_THOUGHT</game></think></thinking>',
      '<maintext id="a > b">通过</maintext>',
    ].join('\n'),
    tags: multi,
  },
  {name: 'reference_raw_script_unclosed_inline', raw: '<script>var template = `unterminated</script><content>正文</content>', tags: d},
  {name: 'reference_style_fake_close', raw: '<content><style>.x::before{content:"</content>"}</style>正文</content>', tags: d},
  {name: 'reference_outer_with_unclosed_sibling', raw: '<content>首段</content><maintext>生成中', tags: multi},
  {name: 'reference_empty_after_hidden', raw: '<content><think>不显示</think></content>', tags: d},
  {name: 'reference_unclosed_inline_prev_paragraph', raw: '草稿 `\n\n<content>正文</content>\n\n另一个 `', tags: d},
  {name: 'reference_unwrap_preserve_code_marks', raw: '<content>保留 ``<maintext>示例</maintext>``</content>', tags: multi},
  {name: 'reference_closed_attrs_case', raw: '<CONTENT data-x="a > <b>" id=1>正文</CONTENT>', tags: d},
  {name: 'reference_img_only', raw: '<content><img src="x.png"></content>', tags: d},
  {name: 'reference_hr_only', raw: '<content><hr></content>', tags: d},
  {name: 'reference_self_closing_selected', raw: '<content/>正文', tags: d},
  {name: 'reference_unclosed_inline_then_tilde_fence', raw: '草稿 `无闭合\n~~~\n<content>示例</content>\n~~~', tags: d},
  {name: 'reference_malformed_nested_hidden', raw: '<thinking>HID<think><game>FAKE</game></think></thinking><maintext>通过</maintext>', tags: multi},
  {name: 'reference_fence_close_lone_cr_before_text', raw: '```\n<content>OK</content>\n```\rTEXT<content>REAL</content>', tags: d},
  {name: 'reference_fence_close_lone_cr_line_start', raw: '```\n<content>OK</content>\r```\rTEXT<content>REAL</content>', tags: d},
  {name: 'reference_fence_close_u2028_before_text', raw: '```\n<content>OK</content>\n```\u2028TEXT<content>REAL</content>', tags: d},
  {name: 'reference_fence_close_u2029_line_start', raw: '```\n<content>OK</content>\u2029```\u2029TEXT<content>REAL</content>', tags: d},
];

const expected = cases.map(({name, raw, tags}) => {
  const inspection = inspectReaderText(raw, tags);
  const projectOnly = projectReaderText(raw, tags);
  if (projectOnly !== inspection.text) {
    throw new Error(`${name}: projectReaderText 与 inspectReaderText 不一致`);
  }
  return {
    name,
    raw,
    tags,
    expected: {
      text: inspection.text,
      state: inspection.state,
      reason: inspection.reason,
      openings: inspection.openings,
      closings: inspection.closings,
      unwrapped: inspection.text === null ? null : unwrapReaderTags(inspection.text, tags),
    },
  };
});

const parseCases = [
  {input: '<story-body>, SCENE:TEXT, story-body', tags: ['story-body', 'scene:text']},
  {input: 'thinking', tags: null},
  {input: 'content, game、maintext', tags: ['content', 'game', 'maintext']},
  {input: '', tags: null},
];

const golden = {
  source: {
    repo: 'https://github.com/zgy-team/st-remote',
    version: 'st-remote-poc 0.1.23',
    commit: 'fad750b5cd92ae1b462f8c0dd260aa2a44c0c761',
    file: 'st-remote-poc/extension/reader-tags.js',
  },
  description: '正文标签投影、诊断与 unwrap 的跨语言金样；由 tooling/export-reader-tag-goldens.mjs 从参考 JS 生成，Dart 不得私改期望。',
  cases: expected,
  parseCases: parseCases.map(({input, tags}) => ({
    input,
    expected: tags === null ? null : tags,
    actual: mod.parseReaderTags(input),
  })),
};
for (const item of golden.parseCases) {
  if (JSON.stringify(item.actual) !== JSON.stringify(item.expected)) {
    throw new Error(`parseReaderTags ${JSON.stringify(item.input)} 实际 ${JSON.stringify(item.actual)}`);
  }
  delete item.actual;
}

const serialized = JSON.stringify(golden, null, 2)
  .replace(/\u2028/g, '\\u2028')
  .replace(/\u2029/g, '\\u2029');
writeFileSync(outPath, `${serialized}\n`, 'utf8');
console.log(`wrote ${cases.length} cases and ${parseCases.length} parse cases -> ${outPath}`);
