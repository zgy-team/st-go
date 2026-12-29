import 'package:st_render_assets/st_render_assets.dart';
import 'package:test/test.dart';

DisplayRequest _request(
  String raw, {
  List<String> excluded = const <String>[],
  DisplayRegexConfig regex = const DisplayRegexConfig(),
}) {
  return DisplayRequest(
    rawText: raw,
    name: 'Mira',
    characterName: 'Mira',
    excludedTags: excluded,
    regex: regex,
  );
}

void main() {
  group('Issue #9 R0 可配置额外隐藏标签', () {
    test('解析空值/重复/大小写、拒绝非法与内置标签', () {
      expect(parseReaderExcludedTags(''), isEmpty);
      expect(parseReaderExcludedTags('  '), isEmpty);
      expect(
        parseReaderExcludedTags('Internal_Note, <meta_rule>；internal_note'),
        ['internal_note', 'meta_rule'],
      );
      expect(parseReaderExcludedTags('<bad!tag>'), isNull);
      expect(parseReaderExcludedTags('content'), isNull);
      expect(parseReaderExcludedTags('think'), isNull);
      expect(
        parseReaderExcludedTags('toolongtagname_aaaaaaaaaaaaaaaa'),
        isNull,
      );
    });

    test('正文内与顶层自定义隐藏标签连同嵌套内容移除', () {
      const raw =
          '<internal_note>顶层秘密</internal_note>'
          '<content>可见<internal_note>内层<internal_note>嵌套秘密</internal_note>'
          '秘密结尾</internal_note>尾文</content>';
      final inspection = inspectReaderText(
        raw,
        excludedTags: const ['internal_note'],
      );
      expect(inspection.text, '<content>可见尾文</content>');
      expect(inspection.text, isNot(contains('秘密')));
      final rendered = renderDisplay(
        _request(raw, excluded: const ['internal_note']),
      );
      expect(rendered.text, '可见尾文');
      expect(rendered.text, isNot(contains('秘密')));
    });

    test('未闭合自定义块隐藏到末尾，自闭合只移除标签', () {
      const unclosed = '<content>正文</content><internal_note>尾巴秘密';
      expect(
        inspectReaderText(unclosed, excludedTags: const ['internal_note']).text,
        '<content>正文</content>',
      );
      final rendered = renderDisplay(
        _request(unclosed, excluded: const ['internal_note']),
      );
      expect(rendered.text, '正文');
      expect(rendered.text, isNot(contains('尾巴秘密')));
      expect(
        renderDisplay(
          _request(
            '<content>A<internal_note/>B</content>',
            excluded: const ['internal_note'],
          ),
        ).text,
        'AB',
      );
    });

    test('代码围栏/行内代码/注释/转义中的示例标签不被误删', () {
      const raw =
          '<content>'
          ''
          '```\n<internal_note>示例</internal_note>\n```\n'
          '`<internal_note>行内</internal_note>` '
          '<!-- <internal_note>注释</internal_note> --> '
          '\\<internal_note>转义</internal_note> 结尾'
          '</content>';
      final result = renderDisplay(
        _request(raw, excluded: const ['internal_note']),
      );
      expect(result.text, contains('示例'));
      expect(result.text, contains('行内'));
      expect(result.text, contains('转义'));
      expect(result.text, isNot(contains('<!--')));
    });

    test('显示正则不能重新露出或注入自定义隐藏标签', () {
      final redact = DisplayRegexConfig(
        scripts: const [
          DisplayRegexScript(
            id: 'r1',
            name: 'rewrite',
            findRegex: '/秘密/g',
            replaceString: 'LEAK',
            placement: [regexPlacementAiOutput],
            markdownOnly: true,
          ),
        ],
      );
      final hiddenBeforeRegex = renderDisplay(
        _request(
          '<content>正文<internal_note>秘密</internal_note>尾文</content>',
          excluded: const ['internal_note'],
          regex: redact,
        ),
      );
      expect(hiddenBeforeRegex.text, '正文尾文');
      expect(hiddenBeforeRegex.text, isNot(contains('LEAK')));

      final inject = DisplayRegexConfig(
        scripts: const [
          DisplayRegexScript(
            id: 'r2',
            name: 'inject',
            findRegex: '/替换/g',
            replaceString: '替换<internal_note>注入秘密</internal_note>后',
            placement: [regexPlacementAiOutput],
            markdownOnly: true,
          ),
        ],
      );
      final hiddenAfterRegex = renderDisplay(
        _request(
          '<content>前 替换</content>',
          excluded: const ['internal_note'],
          regex: inject,
        ),
      );
      expect(hiddenAfterRegex.text, contains('替换'));
      expect(hiddenAfterRegex.text, contains('后'));
      expect(hiddenAfterRegex.text, isNot(contains('注入秘密')));
    });

    test('用户消息也遵循额外隐藏设置', () {
      final result = renderDisplay(
        DisplayRequest(
          rawText: '输入<internal_note>私密元信息</internal_note>正文',
          name: '你',
          characterName: 'Mira',
          isUser: true,
          excludedTags: const ['internal_note'],
        ),
      );
      expect(result.text, '输入正文');
      expect(result.text, isNot(contains('私密元信息')));
    });

    test('额外隐藏标签进入请求与渲染缓存 key', () {
      const raw = '<content>正文<internal_note>秘密</internal_note>结尾</content>';
      final base = _request(raw);
      final hidden = _request(raw, excluded: const ['internal_note']);
      expect(computeRequestKey(base), isNot(computeRequestKey(hidden)));
      expect(
        computeRenderKey(base, '正文秘密结尾', DisplayRenderMode.markdown),
        isNot(computeRenderKey(hidden, '正文秘密结尾', DisplayRenderMode.markdown)),
      );
    });
  });
}
