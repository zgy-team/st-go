// 从 st-remote JS 的 Markdown 代码字面词法器生成跨语言金样（Issue #9 R0）。
// 用法：
//   ST_REMOTE_READER_TAGS_JS=<st-remote>/st-remote-poc/extension/reader-tags.js
//   ST_REMOTE_COMMIT=<st-remote code commit> node tooling/export-reader-code-goldens.mjs [out.json]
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
  resolve(
    root,
    'packages/st_render_assets/test/goldens/st_remote_0_1_26_reader_code.json',
  );
const mod = await import(pathToFileURL(jsPath).href);
const {inspectReaderText, projectReaderText, readerCodeRanges, unwrapReaderTags} =
  mod;

const tags = ['content'];
const cases = [
  {
    name: 'r0_indented_code_then_real_body',
    raw: '    <content>FAKE_INDENT</content>\n\n<content>REAL_BODY</content>',
  },
  {
    name: 'r0_quote_tilde_fence_then_real_body',
    raw:
      '> ~~~xml\n> <content>FAKE_QUOTE</content>\n> ~~~\n\n<content>REAL_BODY</content>',
  },
  {
    name: 'r0_crlf_indented_code',
    raw: '    <content>FAKE_CRLF</content>\r\n\r\n<content>REAL_CRLF</content>',
  },
  {
    name: 'r0_tab_indented_code',
    raw: '\t<content>FAKE_TAB</content>\n\n<content>REAL_TAB</content>',
  },
  {
    name: 'r0_nested_quote_fence',
    raw:
      '> > ~~~xml\n> > <content>FAKE_NESTED_QUOTE</content>\n> > ~~~\n\n<content>REAL_NESTED</content>',
  },
  {
    name: 'r0_list_fence',
    raw:
      '- ~~~md\n  <content>FAKE_LIST</content>\n  ~~~\n\n<content>REAL_LIST</content>',
  },
  {
    name: 'r0_nested_list_fence',
    raw:
      '- - ~~~\n    <content>FAKE_NESTED_LIST</content>\n    ~~~\n\n<content>REAL_NESTED_LIST</content>',
  },
  {
    name: 'r0_unclosed_quote_fence_ends_with_container',
    raw:
      '> ~~~\n> <content>FAKE_UNCLOSED</content>\n<content>REAL_AFTER_QUOTE</content>',
  },
  {
    name: 'r0_unclosed_top_fence_hides_to_eof',
    raw:
      '```\n<content>FAKE_OPEN_FENCE</content>\n<content>SHOULD_STAY_HIDDEN</content>',
  },
  {
    name: 'r0_indented_code_then_adjacent_real_tags',
    raw:
      '    <content>FAKE_A</content><content>FAKE_B</content>\n<content>REAL_A</content><content>REAL_B</content>',
  },
  {
    name: 'r0_indented_example_inside_real_body',
    raw:
      '<content>真实前文\n\n    <content>代码示例</content>\n</content>',
  },
  {
    name: 'r0_only_indented_example_is_missing',
    raw: '    <content>FAKE_ONLY</content>',
  },
  {
    name: 'r0_paragraph_continuation_is_not_code',
    raw: '段落文字\n    <content>仍是正文</content>',
  },
  {
    name: 'r0_list_relative_indent_is_body',
    raw: '- item\n\n    <content>LIST_REAL</content>',
  },
  {
    name: 'r0_list_relative_six_indent_is_code',
    raw:
      '- item\n\n      <content>FAKE_LIST_INDENT</content>\n\n<content>REAL_AFTER_LIST</content>',
  },
  {
    name: 'r0_quote_indented_code',
    raw:
      '> 段落\n>\n>     <content>FAKE_QUOTE_INDENT</content>\n\n<content>REAL_AFTER_QUOTE_CODE</content>',
  },
  {
    name: 'r0_quote_paragraph_continuation_is_not_code',
    raw: '> 段落\n>     <content>QUOTE_CONTINUATION</content>',
  },
  {
    name: 'r0_raw_script_wins_over_indented_code',
    raw: '<script>\n    <content>FAKE_SCRIPT</content>\n</script>\n<content>REAL_SCRIPT</content>',
  },
];

const expected = cases.map(({name, raw}) => {
  const inspection = inspectReaderText(raw, tags);
  const projected = projectReaderText(raw, tags);
  if (projected !== inspection.text) {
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
      unwrapped:
        inspection.text === null
          ? null
          : unwrapReaderTags(inspection.text, tags),
      codeRanges: readerCodeRanges(raw),
    },
  };
});

const golden = {
  source: {
    repo: 'https://github.com/zgy-team/st-remote',
    version: 'st-remote-poc 0.1.26',
    commit: process.env.ST_REMOTE_COMMIT ?? 'working-tree',
    file: 'st-remote-poc/extension/reader-tags.js',
  },
  description:
    'Issue #9 R0 Markdown 代码字面边界跨语言金样；由 JS 实现生成，Dart/JS 测试共同读取，不得手改期望。',
  cases: expected,
};
writeFileSync(outPath, `${JSON.stringify(golden, null, 2)}\n`, 'utf8');
console.log(`wrote ${expected.length} code-range cases -> ${outPath}`);
