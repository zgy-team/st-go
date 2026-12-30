import 'package:st_render_assets/st_render_assets.dart';
import 'package:test/test.dart';

const _multi = ['content', 'game', 'maintext'];

DisplayRequest _request(String raw, {List<String> tags = defaultReaderTags}) {
  return DisplayRequest(
    rawText: raw,
    name: 'Mira',
    characterName: 'Mira',
    readerTags: tags,
  );
}

void main() {
  group('Issue #1 正文标签投影回归', () {
    test('完整父标签遇未闭合子标签时保留父与后续兄弟，不吞正文', () {
      const raw = '<content>明确正文<game>未闭合子段</content><maintext>下一段</maintext>';
      final projected = projectReaderText(raw, tags: _multi);
      expect(projected, '<content>明确正文</content><maintext>下一段</maintext>');
      expect(projected, isNot(contains('未闭合子段')));
      expect(unwrapReaderTags(projected!, _multi), '明确正文\n\n下一段');
    });

    test('行内代码与围栏示例中的伪标签不会成为正文', () {
      const samples = <String>[
        '示例 `<content>伪正文</content>`',
        '示例\n```xml\n<content>伪正文</content>\n```',
        '````md\n```\n<content>伪正文</content>\n````',
        '~~~\n<content>伪正文</content>\n~~~',
      ];
      for (final raw in samples) {
        expect(projectReaderText(raw, tags: _multi), isNull, reason: raw);
        final result = renderDisplay(_request(raw, tags: _multi));
        expect(result.missingBody, isTrue, reason: raw);
        expect(result.text, isNot(contains('伪正文')), reason: raw);
      }
    });

    test('转义标签与隐藏思考内的伪正文都不显示', () {
      const escaped = r'\<content>伪正文</content>';
      expect(projectReaderText(escaped, tags: _multi), isNull);
      expect(
        renderDisplay(_request(escaped, tags: _multi)).text,
        isNot(contains('伪正文')),
      );

      const hidden = '<think>隐藏思考<content>伪正文</content>';
      expect(projectReaderText(hidden, tags: _multi), isNull);
      expect(
        renderDisplay(_request(hidden, tags: _multi)).text,
        isNot(contains('伪正文')),
      );
    });

    test('示例和真实标签混合时只输出真实正文', () {
      const raw = '示例 `<content>伪正文</content>`\n<maintext>真实正文</maintext>';
      final projected = projectReaderText(raw, tags: _multi);
      expect(projected, '\n<maintext>真实正文</maintext>');
      expect(projected, isNot(contains('伪正文')));
      expect(unwrapReaderTags(projected!, _multi), '\n真实正文');
      final rendered = renderDisplay(_request(raw, tags: _multi));
      expect(rendered.missingBody, isFalse);
      expect(rendered.text, contains('真实正文'));
      expect(rendered.text, isNot(contains('伪正文')));
    });

    test('完整嵌套标签与正常思考外壳保持兼容，未闭合正文仍拒绝', () {
      const normal =
          '<think>隐藏思考</think><content>明确正文<game>有效子段</game></content><maintext>下一段</maintext>';
      final projected = projectReaderText(normal, tags: _multi);
      expect(projected, contains('<content>明确正文<game>有效子段</game></content>'));
      expect(projected, contains('<maintext>下一段</maintext>'));
      expect(projected, isNot(contains('隐藏思考')));
      expect(unwrapReaderTags(projected!, _multi), '明确正文有效子段\n\n下一段');

      const unclosed = '<content>未闭合正文';
      expect(projectReaderText(unclosed, tags: _multi), isNull);
      final rendered = renderDisplay(_request(unclosed, tags: _multi));
      expect(rendered.missingBody, isTrue);
      expect(rendered.text, isNot(contains('未闭合正文')));
    });

    test('raw style 内的伪闭合标签不提前结束正文，且 style 仍按既有契约过滤', () {
      const raw =
          '<content><style>.x::before{content:"</content>"}</style>正文</content>';
      final projected = projectReaderText(raw, tags: defaultReaderTags);
      expect(projected, '<content>正文</content>');
      expect(unwrapReaderTags(projected!, defaultReaderTags), '正文');
    });
  });

  group('Issue #1 unwrap 与缺失提示回归', () {
    test('不同选中标签相邻时保留正文分隔，代码里的标记不被移除', () {
      expect(
        unwrapReaderTags('<story-body>第一段</story-body><aside>第二段</aside>', [
          'story-body',
          'aside',
        ]),
        '第一段\n\n第二段',
      );
      expect(
        unwrapReaderTags(
          '<content>保留 ``<maintext>示例</maintext>``</content>',
          _multi,
        ),
        '保留 ``<maintext>示例</maintext>``',
      );
      expect(
        unwrapReaderTags('<story-body>前<aside>中</aside>后</story-body>', [
          'story-body',
          'aside',
        ]),
        '前中后',
      );
    });

    test('默认缺失提示保持兼容，自定义标签提示不回显原正文或默认标签', () {
      final defaultMissing = renderDisplay(_request('只有普通文字'));
      expect(defaultMissing.missingBody, isTrue);
      expect(defaultMissing.text, missingBodyHint);
      expect(defaultMissing.text, isNot(contains('只有普通文字')));

      const tags = ['game', 'maintext'];
      final customMissing = renderDisplay(_request('普通文字', tags: tags));
      expect(customMissing.missingBody, isTrue);
      expect(customMissing.text, contains('<game>、<maintext>'));
      expect(customMissing.text, isNot(contains('<content>')));
      expect(customMissing.text, isNot(contains('普通文字')));
    });

    test('缺失原因按当前标签区分为未闭合、示例隐藏与空正文', () {
      const tags = ['game', 'maintext'];
      final unclosed = renderDisplay(_request('<maintext>尚未完成', tags: tags));
      expect(unclosed.missingBody, isTrue);
      expect(unclosed.text, contains('尚未完整闭合'));
      expect(unclosed.text, contains('<maintext>'));
      expect(unclosed.text, isNot(contains('尚未完成')));

      final hidden = renderDisplay(
        _request('示例 `<maintext>假正文</maintext>`', tags: tags),
      );
      expect(hidden.missingBody, isTrue);
      expect(hidden.text, contains('隐藏块、代码示例或转义文本内'));
      expect(hidden.text, contains('<maintext>'));
      expect(hidden.text, isNot(contains('假正文')));

      final empty = renderDisplay(
        _request('<maintext><think>空正文思考</think></maintext>', tags: tags),
      );
      expect(empty.missingBody, isTrue);
      expect(empty.text, contains('过滤后正文为空'));
      expect(empty.text, contains('<maintext>'));
      expect(empty.text, isNot(contains('空正文思考')));
    });

    test('标签投影/隐藏语义变化递增 rendererVersion', () {
      // v1.124（Issue #8）改为结构扫描 BBI：未闭合/跨边界块严格隐藏，
      // 代码示例不作为真实配图；输出语义变化必须让旧缓存 key 自然失效。
      // 输出语义变化必须让旧的进程内与持久化渲染缓存 key 自然失效。
      expect(rendererVersion, 'm1.29.0');
    });
  });

  group('围栏闭合行结束符与 st-remote 0.1.23 参考一致', () {
    test('孤立 CR、LS、PS 可结束闭合围栏，围栏后的真实正文不被吞', () {
      const samples = <String, String>{
        '孤立 CR 后还有正文':
            '```\n<content>OK</content>\n```\rTEXT<content>REAL</content>',
        '孤立 CR 作为闭合行起点':
            '```\n<content>OK</content>\r```\rTEXT<content>REAL</content>',
        'U+2028 后还有正文':
            '```\n<content>OK</content>\n```\u2028TEXT<content>REAL</content>',
        'U+2029 作为闭合行起点': '```\n<content>OK</content>\u2029```\u2029TEXT<content>REAL</content>',
      };
      for (final entry in samples.entries) {
        final raw = entry.value;
        final inspection = inspectReaderText(raw, tags: const ['content']);
        expect(inspection.text, '<content>REAL</content>', reason: entry.key);
        expect(inspection.state.name, 'ready', reason: entry.key);
        expect(inspection.reason, isNull, reason: entry.key);
        expect(inspection.openings, 1, reason: entry.key);
        expect(inspection.closings, 1, reason: entry.key);
        expect(
          projectReaderText(raw, tags: const ['content']),
          '<content>REAL</content>',
          reason: entry.key,
        );
        final rendered = renderDisplay(_request(raw, tags: const ['content']));
        expect(rendered.missingBody, isFalse, reason: entry.key);
        expect(rendered.text, contains('REAL'), reason: entry.key);
        expect(rendered.text, isNot(contains('OK')), reason: entry.key);
        expect(rendered.text, isNot(contains('TEXT')), reason: entry.key);
      }
    });

    test('CRLF 闭合行与围栏外文本过滤保持原有行为', () {
      const raw =
          '```\n<content>OK</content>\r\n```\r\nTEXT<content>REAL</content>';
      final inspection = inspectReaderText(raw, tags: const ['content']);
      expect(inspection.text, '<content>REAL</content>');
      expect(inspection.state.name, 'ready');
      expect(inspection.openings, 1);
      expect(inspection.closings, 1);
    });
  });
}
