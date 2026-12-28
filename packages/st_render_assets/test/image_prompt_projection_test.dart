import 'package:st_render_assets/st_render_assets.dart';
import 'package:test/test.dart';

DisplayRequest _request(String raw, {bool isUser = false}) => DisplayRequest(
  rawText: raw,
  name: isUser ? '你' : 'Alice',
  characterName: 'Alice',
  isUser: isUser,
  depth: 0,
);

void main() {
  group('Issue #8 BBI 提示词结构投影', () {
    test('残缺块跨过正文闭合标签也不泄漏 prompt', () {
      const raw = '<content>正文<bbi_image>IMAGE_PROMPT</content>';
      final assistant = renderDisplay(_request(raw));
      expect(assistant.missingBody, isTrue);
      expect(assistant.text, isNot(contains('IMAGE_PROMPT')));
      expect(assistant.text, isNot(contains('bbi_image')));

      final inspection = inspectReaderText(raw);
      expect(inspection.text, isNull);
      expect(inspection.state, ReaderTextState.incomplete);

      final user = renderDisplay(
        _request('开头<BBI_IMAGE>USER_IMAGE_PROMPT</content>尾部', isUser: true),
      );
      expect(user.text, isNot(contains('USER_IMAGE_PROMPT')));
      expect(user.text, isNot(contains('bbi_image')));
    });

    test('残缺块不吞掉它之前可证明的正文或同级真实正文块', () {
      const raw =
          '<content>第一段</content><content>第二段<bbi_image>SECRET_2</content>';
      final result = renderDisplay(_request(raw));
      expect(result.text, contains('第一段'));
      expect(result.text, isNot(contains('第二段')));
      expect(result.text, isNot(contains('SECRET_2')));

      final direct = hideImageTagPrompt('可见<bbi_image>TAIL_PROMPT');
      expect(direct, '可见');
    });

    test('完整块只产生一个槽位并保留前后正文', () {
      const raw =
          '<content>前<bbi_image prompt="x">HIDDEN</bbi_image>中'
          '<BBI_IMAGE>OUTER<bbi_image>INNER</bbi_image>OUTER_TAIL</BBI_IMAGE>后</content>';
      final inspection = inspectReaderText(raw);
      expect(inspection.text, isNotNull);
      expect(inspection.text, isNot(contains('HIDDEN')));
      expect(inspection.text, isNot(contains('OUTER')));
      expect(inspection.text, isNot(contains('INNER')));
      expect(
        '<div data-bbi-slot=""></div>'.allMatches(inspection.text!).length,
        2,
      );
      expect(
        inspection.text,
        '<content>前<div data-bbi-slot=""></div>中'
        '<div data-bbi-slot=""></div>后</content>',
      );

      final result = renderDisplay(_request(raw));
      expect(result.missingBody, isFalse);
      expect(result.text, isNot(contains('HIDDEN')));
      expect(result.text, isNot(contains('OUTER')));
      expect('data-bbi-slot'.allMatches(result.text).length, 2);
    });

    test('围栏、行内代码、注释与转义示例保持原样且不生成槽位', () {
      const escaped =
          '示例 `<bbi_image>INLINE</bbi_image>` 和 '
          r'\<bbi_image>ESCAPED\</bbi_image>'
          ' 以及 <!-- <bbi_image>COMMENT</bbi_image> -->';
      expect(hideImageTagPrompt(escaped), escaped);

      const fenced =
          '<content>看代码\n```html\n'
          '<bbi_image>CODE_PROMPT</bbi_image>\n'
          '```\n尾文</content>';
      expect(hideImageTagPrompt(fenced), fenced);
      final inspection = inspectReaderText(fenced);
      expect(inspection.text, isNotNull);
      expect(inspection.text, contains('CODE_PROMPT'));
      expect(inspection.text, isNot(contains('data-bbi-slot')));

      final rendered = renderDisplay(_request(fenced));
      expect(rendered.missingBody, isFalse);
      expect(rendered.text, contains('CODE_PROMPT'));
      expect(rendered.text, isNot(contains('data-bbi-slot')));
    });

    test('围栏内残缺示例不触发吞尾，围栏外残缺真实块才隐藏尾部', () {
      const codeThenRealUnclosed =
          '```\n<bbi_image>CODE</bbi_image>\n```\n尾文'
          '<bbi_image>REAL_PROMPT';
      expect(
        hideImageTagPrompt(codeThenRealUnclosed),
        '```\n<bbi_image>CODE</bbi_image>\n```\n尾文',
      );
      expect(hideImageTagPrompt('前<bBi_Image>REAL_TAIL'), '前');
      expect(
        hideImageTagPrompt('前</bbi_image>后<bbi_image>X</bbi_image>终'),
        '前后<div data-bbi-slot=""></div>终',
      );
    });
  });
}
