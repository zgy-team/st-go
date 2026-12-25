import 'package:st_render_assets/st_render_assets.dart';
import 'package:test/test.dart';

DisplayRegexScript _script(
  String find, {
  String replace = 'X',
  int substituteRegex = 0,
}) => DisplayRegexScript(
  id: 'cache-test',
  name: 'cache-test',
  findRegex: find,
  replaceString: replace,
  markdownOnly: true,
  substituteRegex: substituteRegex,
  placement: const [regexPlacementAiOutput],
);

String _apply(
  String input,
  DisplayRegexScript script, {
  String char = 'Alice',
}) => applyDisplayRegexScript(
  input,
  script,
  characterName: char,
  userName: 'Bob',
  isMarkdown: true,
);

void main() {
  setUp(debugResetDisplayRegexCache);

  group('显示正则编译缓存', () {
    test('同一静态正则跨楼层复用编译结果，输出保持不变', () {
      final script = _script('/foo/gi', replace: '[bar]');
      expect(_apply('Foo foo FOO', script), '[bar] [bar] [bar]');
      expect(debugDisplayRegexParseCount, 1);

      // 旧实现每次 apply 都重建 RegExp；缓存命中后不应再解析/编译。
      for (var i = 0; i < 100; i++) {
        expect(debugDisplayRegexParseCount, 1);
        expect(_apply('floor $i: foo', script), 'floor $i: [bar]');
      }
      expect(debugDisplayRegexParseCount, 1);
      expect(debugDisplayRegexCacheSize, 1);
    });

    test('宏替换后的最终 pattern 作为缓存键，不串角色也不丢 flags', () {
      final macro = _script(
        '/{{char}}|{{user}}/g',
        replace: r'[$0]',
        substituteRegex: 1,
      );
      expect(_apply('Alice and Bob', macro), '[Alice] and [Bob]');
      expect(debugDisplayRegexParseCount, 1);
      expect(_apply('Alice and Bob', macro), '[Alice] and [Bob]');
      expect(debugDisplayRegexParseCount, 1);

      expect(
        _apply('Carol and Bob', macro, char: 'Carol'),
        '[Carol] and [Bob]',
      );
      expect(debugDisplayRegexParseCount, 2);
      expect(debugDisplayRegexCacheSize, 2);

      final caseSensitive = _script('/foo/g', replace: 'x');
      final caseInsensitive = _script('/foo/ig', replace: 'y');
      expect(_apply('FOO foo', caseSensitive), 'FOO x');
      expect(_apply('FOO foo', caseInsensitive), 'y y');
      expect(debugDisplayRegexParseCount, 4);
      expect(_apply('FOO foo', caseInsensitive), 'y y');
      expect(debugDisplayRegexParseCount, 4);
    });

    test('缓存有界并按 LRU 淘汰；非法 pattern 也缓存跳过且不破坏正文', () {
      for (var i = 0; i < 150; i++) {
        expect(_apply('word$i', _script('/word$i/g', replace: 'w')), 'w');
      }
      expect(debugDisplayRegexParseCount, 150);
      expect(debugDisplayRegexCacheSize, 128);

      // 最近使用的 word149 仍命中；最旧的 word0 已被淘汰需重新编译。
      _apply('word149', _script('/word149/g', replace: 'w'));
      expect(debugDisplayRegexParseCount, 150);
      _apply('word0', _script('/word0/g', replace: 'w'));
      expect(debugDisplayRegexParseCount, 151);
      expect(debugDisplayRegexCacheSize, 128);

      final invalid = _script('not-a-regex-literal', replace: 'never');
      expect(_apply('keep me', invalid), 'keep me');
      expect(debugDisplayRegexParseCount, 152);
      expect(_apply('keep me', invalid), 'keep me');
      expect(debugDisplayRegexParseCount, 152);
    });
  });
}
