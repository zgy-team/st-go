import 'package:st_render_assets/st_render_assets.dart';
import 'package:test/test.dart';

DisplayRequest _request(String raw, {List<String> tags = defaultReaderTags}) {
  return DisplayRequest(
    rawText: raw,
    name: 'Mira',
    characterName: 'Mira',
    readerTags: tags,
  );
}

void main() {
  group('Issue #9 R0 Markdown 代码字面不泄漏假正文标签', () {
    test('A 四空格缩进代码块中的标签不是正文（必须保留 REAL，仅忽略代码）', () {
      const raw =
          '    <content>FAKE_INDENT</content>\n\n<content>REAL_BODY</content>';
      final inspection = inspectReaderText(raw, tags: defaultReaderTags);
      expect(inspection.text, '\n\n<content>REAL_BODY</content>');
      expect(inspection.state.name, 'ready');
      expect(inspection.reason, isNull);
      expect(inspection.openings, 1);
      expect(inspection.closings, 1);
      final projected = projectReaderText(raw, tags: defaultReaderTags);
      expect(projected, '\n\n<content>REAL_BODY</content>');
      expect(unwrapReaderTags(projected!, defaultReaderTags), '\n\nREAL_BODY');
      final rendered = renderDisplay(_request(raw));
      expect(rendered.missingBody, isFalse);
      expect(rendered.text, contains('REAL_BODY'));
      expect(rendered.text, isNot(contains('FAKE_INDENT')));
    });

    test('B 引用块中的波浪线围栏是代码字面，不把示例标签当正文', () {
      const raw =
          '> ~~~xml\n'
          '> <content>FAKE_QUOTE</content>\n'
          '> ~~~\n'
          '\n'
          '<content>REAL_BODY</content>';
      final inspection = inspectReaderText(raw, tags: defaultReaderTags);
      expect(inspection.text, '\n\n<content>REAL_BODY</content>');
      expect(inspection.state.name, 'ready');
      expect(inspection.reason, isNull);
      expect(inspection.openings, 1);
      expect(inspection.closings, 1);
      final projected = projectReaderText(raw, tags: defaultReaderTags);
      expect(projected, '\n\n<content>REAL_BODY</content>');
      expect(unwrapReaderTags(projected!, defaultReaderTags), '\n\nREAL_BODY');
      final rendered = renderDisplay(_request(raw));
      expect(rendered.missingBody, isFalse);
      expect(rendered.text, contains('REAL_BODY'));
      expect(rendered.text, isNot(contains('FAKE_QUOTE')));
    });
  });

  group('Issue #9 R0 Markdown 容器、缩进与段落延续边界', () {
    test('CRLF 四空格缩进代码块仍被保护', () {
      const raw =
          '    <content>FAKE_CRLF</content>\r\n'
          '\r\n'
          '<content>REAL_CRLF</content>';
      final inspection = inspectReaderText(raw, tags: defaultReaderTags);
      expect(inspection.state.name, 'ready');
      expect(inspection.text, '\r\n\r\n<content>REAL_CRLF</content>');
      expect(inspection.text, isNot(contains('FAKE_CRLF')));
      expect(
        unwrapReaderTags(inspection.text!, defaultReaderTags),
        '\r\n\r\nREAL_CRLF',
      );
    });

    test('Tab 缩进代码块在消息开头按四列代码处理', () {
      const raw =
          '\t<content>FAKE_TAB</content>\n\n<content>REAL_TAB</content>';
      final inspection = inspectReaderText(raw, tags: defaultReaderTags);
      expect(inspection.state.name, 'ready');
      expect(inspection.text, '\n\n<content>REAL_TAB</content>');
      expect(inspection.text, isNot(contains('FAKE_TAB')));
      final rendered = renderDisplay(_request(raw));
      expect(rendered.text, contains('REAL_TAB'));
      expect(rendered.text, isNot(contains('FAKE_TAB')));
    });

    test('嵌套引用块围栏和嵌套列表围栏都被识别', () {
      const quoted =
          '> > ~~~xml\n'
          '> > <content>FAKE_NESTED_QUOTE</content>\n'
          '> > ~~~\n'
          '\n'
          '<content>REAL_NESTED</content>';
      expect(
        inspectReaderText(quoted, tags: defaultReaderTags).text,
        '\n\n<content>REAL_NESTED</content>',
      );

      const listed =
          '- ~~~md\n'
          '  <content>FAKE_LIST</content>\n'
          '  ~~~\n'
          '\n'
          '<content>REAL_LIST</content>';
      expect(
        inspectReaderText(listed, tags: defaultReaderTags).text,
        '\n\n<content>REAL_LIST</content>',
      );

      const nestedList =
          '- - ~~~\n'
          '    <content>FAKE_NESTED_LIST</content>\n'
          '    ~~~\n'
          '\n'
          '<content>REAL_NESTED_LIST</content>';
      expect(
        inspectReaderText(nestedList, tags: defaultReaderTags).text,
        '\n\n<content>REAL_NESTED_LIST</content>',
      );
    });

    test('引用围栏不闭合时只保护到引用容器结束，不吞后续真实正文', () {
      const raw =
          '> ~~~\n'
          '> <content>FAKE_UNCLOSED</content>\n'
          '<content>REAL_AFTER_QUOTE</content>';
      final inspection = inspectReaderText(raw, tags: defaultReaderTags);
      expect(inspection.state.name, 'ready');
      expect(inspection.text, '\n<content>REAL_AFTER_QUOTE</content>');
      expect(inspection.text, isNot(contains('FAKE_UNCLOSED')));
      final rendered = renderDisplay(_request(raw));
      expect(rendered.text, contains('REAL_AFTER_QUOTE'));
      expect(rendered.text, isNot(contains('FAKE_UNCLOSED')));
    });

    test('顶层围栏不闭合时仍隐藏到末尾，不把后续标签当真正文', () {
      const raw =
          '```\n'
          '<content>FAKE_OPEN_FENCE</content>\n'
          '<content>SHOULD_STAY_HIDDEN</content>';
      final inspection = inspectReaderText(raw, tags: defaultReaderTags);
      expect(inspection.text, isNull);
      expect(inspection.state.name, 'missing');
      final rendered = renderDisplay(_request(raw));
      expect(rendered.missingBody, isTrue);
      expect(rendered.text, isNot(contains('FAKE_OPEN_FENCE')));
      expect(rendered.text, isNot(contains('SHOULD_STAY_HIDDEN')));
    });

    test('假标签紧邻真标签时只忽略代码字面中的假标签', () {
      const raw =
          '    <content>FAKE_A</content><content>FAKE_B</content>\n'
          '<content>REAL_A</content><content>REAL_B</content>';
      final inspection = inspectReaderText(raw, tags: defaultReaderTags);
      expect(inspection.state.name, 'ready');
      expect(
        inspection.text,
        '\n<content>REAL_A</content><content>REAL_B</content>',
      );
      expect(inspection.text, isNot(contains('FAKE_')));
      final rendered = renderDisplay(_request(raw));
      expect(rendered.text, contains('REAL_A'));
      expect(rendered.text, contains('REAL_B'));
      expect(rendered.text, isNot(contains('FAKE_')));
    });

    test('真正正文里的缩进代码示例完整保留，标签不改变正文边界', () {
      const raw =
          '<content>真实前文\n'
          '\n'
          '    <content>代码示例</content>\n'
          '</content>';
      final inspection = inspectReaderText(raw, tags: defaultReaderTags);
      expect(inspection.state.name, 'ready');
      expect(
        inspection.text,
        '<content>真实前文\n\n    <content>代码示例</content>\n</content>',
      );
      expect(
        unwrapReaderTags(inspection.text!, defaultReaderTags),
        '真实前文\n\n    <content>代码示例</content>\n',
      );
      final rendered = renderDisplay(_request(raw));
      expect(rendered.missingBody, isFalse);
      expect(rendered.text, contains('真实前文'));
      expect(rendered.text, contains('代码示例'));
    });

    test('只有缩进代码示例时严格缺失，不回退原文或显示代码内标签', () {
      const raw = '    <content>FAKE_ONLY</content>';
      final inspection = inspectReaderText(raw, tags: defaultReaderTags);
      expect(inspection.text, isNull);
      expect(inspection.state.name, 'missing');
      expect(inspection.reason?.name, 'hidden');
      final rendered = renderDisplay(_request(raw));
      expect(rendered.missingBody, isTrue);
      expect(rendered.text, isNot(contains('FAKE_ONLY')));
    });

    test('合法段落延续不按缩进代码处理', () {
      const raw = '段落文字\n    <content>仍是正文</content>';
      final inspection = inspectReaderText(raw, tags: defaultReaderTags);
      expect(inspection.state.name, 'ready');
      expect(inspection.text, '<content>仍是正文</content>');
      expect(unwrapReaderTags(inspection.text!, defaultReaderTags), '仍是正文');
    });

    test('列表项内部缩进按内容列判定：相对容器仅四列才是缩进代码', () {
      const bodyInList = '- item\n\n    <content>LIST_REAL</content>';
      final real = inspectReaderText(bodyInList, tags: defaultReaderTags);
      expect(real.state.name, 'ready');
      expect(real.text, '<content>LIST_REAL</content>');

      const codeInList =
          '- item\n'
          '\n'
          '      <content>FAKE_LIST_INDENT</content>\n'
          '\n'
          '<content>REAL_AFTER_LIST</content>';
      final hidden = inspectReaderText(codeInList, tags: defaultReaderTags);
      expect(hidden.state.name, 'ready');
      expect(hidden.text, '\n\n<content>REAL_AFTER_LIST</content>');
      expect(hidden.text, isNot(contains('FAKE_LIST_INDENT')));
    });

    test('引用块缩进代码与引用内段落延续分别处理', () {
      const codeInQuote =
          '> 段落\n'
          '>\n'
          '>     <content>FAKE_QUOTE_INDENT</content>\n'
          '\n'
          '<content>REAL_AFTER_QUOTE_CODE</content>';
      final hidden = inspectReaderText(codeInQuote, tags: defaultReaderTags);
      expect(hidden.state.name, 'ready');
      expect(hidden.text, '\n\n<content>REAL_AFTER_QUOTE_CODE</content>');
      expect(hidden.text, isNot(contains('FAKE_QUOTE_INDENT')));

      const continuation =
          '> 段落\n'
          '>     <content>QUOTE_CONTINUATION</content>';
      final real = inspectReaderText(continuation, tags: defaultReaderTags);
      expect(real.state.name, 'ready');
      expect(real.text, '<content>QUOTE_CONTINUATION</content>');
    });
  });
}
