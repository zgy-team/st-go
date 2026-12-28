import 'package:st_render_assets/st_render_assets.dart';
import 'package:test/test.dart';

DisplayRequest _request(String body) => DisplayRequest(
  rawText: '<content>$body</content>',
  name: 'Alice',
  characterName: 'Alice',
  depth: 0,
);

void main() {
  group('Issue #9 R2 混排 Markdown 与 HTML 保真', () {
    test('同一楼混排 Markdown 与 HTML 使用 Markdown 模式并保留块引用', () {
      const body =
          '**粗体正文**\n\n> 引用段落\n\n'
          '<div class="card"><strong>卡片</strong></div>\n\n*斜体结尾*';
      final result = renderDisplay(_request(body));

      expect(result.mode, DisplayRenderMode.markdown);
      expect(result.text, contains('**粗体正文**'));
      expect(result.text, contains('> 引用段落'));
      expect(
        result.text,
        contains('<div class="card"><strong>卡片</strong></div>'),
      );
      expect(result.text, contains('*斜体结尾*'));
    });

    test('纯 HTML 卡片仍走 HTML 模式', () {
      final result = renderDisplay(
        _request('<div class="card"><strong>卡片</strong></div>'),
      );
      expect(result.mode, DisplayRenderMode.html);
      expect(result.text, '<div class="card"><strong>卡片</strong></div>');
    });

    test('围栏代码里的 HTML 示例不触发 HTML 模式且保持原文', () {
      const body = '真实正文\n```html\n<div>CODE_TEXT</div>\n```\n后文';
      final result = renderDisplay(_request(body));

      expect(result.mode, DisplayRenderMode.markdown);
      expect(result.text, contains('```html\n<div>CODE_TEXT</div>\n```'));
      expect(result.text, contains('真实正文'));
      expect(result.text, contains('后文'));
    });

    test('行内代码里的 HTML 示例不触发 HTML 模式', () {
      const body = '前文 `<div>INLINE_TEXT</div>` 后文';
      final result = renderDisplay(_request(body));

      expect(result.mode, DisplayRenderMode.markdown);
      expect(result.text, contains('`<div>INLINE_TEXT</div>`'));
    });

    test('混排文档仍移除 HTML 里的脚本和事件属性', () {
      const body =
          '**粗体**\n<div class="card" onclick="evil()">安全'
          '<script>evil()</script></div>';
      final result = renderDisplay(_request(body));

      expect(result.mode, DisplayRenderMode.markdown);
      expect(result.text, contains('**粗体**'));
      expect(result.text, contains('<div class="card">安全</div>'));
      expect(result.text, isNot(contains('script')));
      expect(result.text, isNot(contains('evil()')));
      expect(result.text, isNot(contains('onclick')));
    });

    test('围栏与行内代码保留危险 HTML 字面但混排正文仍清洗真实脚本', () {
      const body =
          '**粗体**\n\n'
          '```html\n<script>alert(1)</script>\n```\n\n'
          '示例 `<img src=x onerror=alert(2)>`\n\n'
          '<div onclick="evil()">安全<script>evil()</script></div>';
      final result = renderDisplay(_request(body));

      expect(result.mode, DisplayRenderMode.markdown);
      expect(result.text, contains('```html\n<script>alert(1)</script>\n```'));
      expect(result.text, contains('`<img src=x onerror=alert(2)>`'));
      expect(result.text, contains('<div>安全</div>'));
      expect(result.text, isNot(contains('onclick')));
      expect(result.text, isNot(contains('<script>evil()</script>')));
    });

    test('正文自带占位符样文本不与受保护代码样本冲突', () {
      const body =
          '正文 \uE000STGO_LITERAL_0\uE001 保留\n\n'
          '示例 `<div>CODE_TEXT</div>` 后文';
      final result = renderDisplay(_request(body));

      expect(result.mode, DisplayRenderMode.markdown);
      expect(result.text, contains('正文 \uE000STGO_LITERAL_0\uE001 保留'));
      expect(result.text, contains('`<div>CODE_TEXT</div>`'));
    });

    test('混排 HTML 加水平分隔线与表格时仍保留 Markdown 结构', () {
      const body =
          '<div class="card">卡片</div>\n\n'
          '---\n\n'
          '| 列一 | 列二 |\n| --- | --- |\n| A | B |';
      final result = renderDisplay(_request(body));

      expect(result.mode, DisplayRenderMode.markdown);
      expect(result.text, contains('<div class="card">卡片</div>'));
      expect(result.text, contains('---'));
      expect(result.text, contains('| A | B |'));
    });

    test('CRLF 混排 HTML 与 Markdown 结构仍走 Markdown', () {
      const body =
          '<div class="card">卡片</div>\r\n\r\n'
          '---\r\n\r\n'
          '| 列一 | 列二 |\r\n| --- | --- |\r\n| A | B |';
      final result = renderDisplay(_request(body));

      expect(result.mode, DisplayRenderMode.markdown);
      expect(result.text, contains('<div class="card">卡片</div>'));
      expect(result.text, contains('---'));
      expect(result.text, contains('| A | B |'));
    });
  });
}
