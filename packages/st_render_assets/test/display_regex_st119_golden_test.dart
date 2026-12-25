/// SillyTavern 1.19.0 显示正则兼容金样。
///
/// 来源：真实 SillyTavern 1.19.0（源码提交 `06bde939f`）公开的
/// `public/scripts/extensions/regex/engine.js` 与 `public/scripts/utils.js`
/// 中 `regexFromString` / `runRegexScript` / `getRegexedString`。金样由 Node
/// 直接执行这两段源码得到，输入全部为合成 fixture；宏环境只注入
/// char/user/newline，不读取任何真实账号、聊天或服务器数据。
///
/// 这些用例是 L1 源码契约金样，不代替真实 SillyTavern 浏览器端到端验收。
library;

import 'package:st_render_assets/st_render_assets.dart';
import 'package:test/test.dart';

DisplayRegexScript _script(
  String find,
  String replace, {
  List<String> trim = const [],
  int substitute = 0,
}) {
  return DisplayRegexScript(
    id: 'st119',
    name: 'st119',
    findRegex: find,
    replaceString: replace,
    trimStrings: trim,
    placement: const [regexPlacementAiOutput],
    markdownOnly: true,
    substituteRegex: substitute,
  );
}

String _run(
  String input,
  String find,
  String replace, {
  List<String> trim = const [],
  int substitute = 0,
  String characterName = 'Alice',
  String userName = 'Bob',
}) {
  return applyDisplayRegexScript(
    input,
    _script(find, replace, trim: trim, substitute: substitute),
    characterName: characterName,
    userName: userName,
  );
}

void main() {
  group('ST 1.19 regexFromString 兼容', () {
    test('裸 pattern 按正则执行而不是被跳过', () {
      expect(_run('foo food', 'foo', 'bar'), 'bar food');
      expect(
        _run('x not-a-regex-literal y', 'not-a-regex-literal', 'Z'),
        'x Z y',
      );
    });

    test('非法 flags / 重复 flags 回退为整串字面 pattern 而不是剥离 flags', () {
      expect(_run('x /foo/z foo', '/foo/z', 'BAD'), 'x BAD foo');
      expect(_run('foo foo', '/foo/z', 'BAD'), 'foo foo');
      expect(_run('x /foo/gg foo', '/foo/gg', 'BAD'), 'x BAD foo');
      expect(_run('x /foo/IX foo', '/foo/IX', 'BAD'), 'x BAD foo');
      // ST 1.19 的 whitelist 含 y，但 JS RegExp 不支持 y，因此回退整串字面。
      expect(_run('x /foo/gimsuy foo', '/foo/gimsuy', 'BAD'), 'x BAD foo');
    });

    test('whitelist 内但 JS 不支持的 flags 视为编译失败并跳过', () {
      expect(_run('x foo', '/foo/x', 'BAD'), 'x foo');
      expect(_run('x foo', '/foo/U', 'BAD'), 'x foo');
      expect(_run('x foo', '/foo/A', 'BAD'), 'x foo');
      expect(_run('abc', '/[/g', 'X'), 'abc');
    });

    test('斜杠边界与未 trim 的原始 pattern', () {
      // 无前导斜杠时整串是 pattern：/foo 匹配字面 `/foo`。
      expect(_run('x /foo', '/foo', 'BAD'), 'x BAD');
      // 贪心取最后一个斜杠作为分隔符；/foo/bar 的 flags=bar 非法，回退整串。
      expect(_run('x /foo/bar', '/foo/bar', 'BAD'), 'x BAD');
      expect(_run('x foo/bar', '/foo/bar/', 'BAD'), 'x BAD');
      // flags 为空时 ST 不检查白名单，`/foo/` 仍编译为 pattern `foo`。
      expect(_run('foo food', '/foo/', 'X'), 'X food');
      expect(_run('x /foo/', '/foo/', 'X'), 'x /X/');
      // 两个斜杠在 ST 中回退为空 flags 的 pattern `//`（匹配连续两个斜杠）。
      expect(_run('a // b /', '//', 'X'), 'a X b /');
      // pattern 两端的空格必须保留，不能 trim。
      expect(_run('a  b c', ' b ', 'X'), 'a Xc');
    });
  });

  test('ST 1.19 unicode flag 与零宽全局替换', () {
    expect(_run('a😀b', r'/\u{1F600}/gu', 'X'), 'aXb');
    expect(_run('foo', '/(?=o)/g', 'X'), 'fXoXo');
  });

  group('ST 1.19 替换语义', () {
    test(r'$$ 与 $& 按字面保留，{{match}} 大小写不敏感', () {
      expect(
        _run(
          'foo boo',
          r'/(?<word>\w+)/g',
          r'[$<word>|$$|{{match}}]',
          trim: const ['o'],
        ),
        r'[f|$$|f] [b|$$|b]',
      );
      expect(_run('foo', '/(f)(oo)/g', r'<$&|$1|$2>'), r'<$&|f|oo>');
      expect(
        _run('foo foo', '/foo/g', '[{{MATCH}}|{{Match}}]'),
        '[foo|foo] [foo|foo]',
      );
      expect(_run('foo', '/foo/g', '[{{mAtCh}}]'), '[foo]');
    });

    test('捕获编号贪心读取整段数字，不做一位回退', () {
      expect(_run('foobar', '/(foo)/g', r'[$1][$12][$0]'), '[foo][][foo]bar');
      expect(_run('foobar', '/(f)(oo)/g', r'[$1][$2][$10]'), '[f][oo][]bar');
      expect(_run('foobar', '/(f)(oo)/g', r'[$01][$02]'), '[f][oo]bar');
      expect(_run('foo', '/(foo)/g', r'[$000][$00][$01]'), '[foo][foo][foo]');
      expect(
        _run('foo', '/(foo)/g', r'[$000][$12345678901234567890123456789]'),
        '[foo][]',
      );
    });

    test('缺失 / 空命名组与未闭合语法', () {
      expect(_run('foo', '/(foo)/g', r'[$<>|$<g>]'), r'[$<>|]');
      expect(_run('foo', '/(?<word>foo)/g', r'[$<missing>|$<word>]'), '[|foo]');
      expect(_run('foo', '/(foo)/g', r'[$<foo]'), r'[$<foo]');
      expect(_run('b', '/(?<g>a?)b/g', r'[$<g>|$1]'), '[|]');
      expect(_run('ab', '/(?<g>a?)b/g', r'[$<g>|$1]'), '[a|a]');
    });

    test(r'其余 $ 序列按字面保留，trim 支持宏与逐条替换', () {
      expect(_run('foo', '/(foo)/g', r'$foo $ $1x ${1}'), r'$foo $ foox ${1}');
      expect(
        _run('AliceX bob', r'/(\w+)/g', r'[$1]', trim: const ['{{char}}']),
        '[X] [bob]',
      );
      expect(_run('abc', '/(abc)/g', r'[$1]', trim: const ['', 'b']), '[ac]');
      expect(
        _run('fooXfoo', '/(foo)/g', r'[$1]', trim: const ['X', 'f']),
        '[oo]X[oo]',
      );
    });
  });

  group('ST 1.19 substituteRegex 语义', () {
    test('0 原样不展开宏，pattern 中的 {{char}} 按字面匹配', () {
      expect(_run('Alice {{char}}', '/{{char}}/g', 'X'), 'Alice X');
    });

    test('1 RAW 与 2 ESCAPED 对 char/user 的不同处理', () {
      expect(
        _run(
          'A.B AxB',
          '/{{char}}/g',
          'X',
          substitute: 1,
          characterName: 'A.B',
        ),
        'X X',
      );
      expect(
        _run(
          'A.B (x)/ AxB (x)/',
          '/{{char}}/g',
          'X',
          substitute: 2,
          characterName: 'A.B (x)/',
        ),
        'X AxB (x)/',
      );
      expect(
        _run('Io.N IoxN', '/{{user}}/g', 'X', substitute: 1, userName: 'Io.N'),
        'X X',
      );
    });

    test('1 RAW 保留 {{char}} 原样时替换其结果，未知值不替换', () {
      // RAW 把 /{{char}}/g 展开为 /Alice/g，因此匹配并替换 'Alice'。
      expect(
        _run('Alice {{char}}', '/{{char}}/g', 'X', substitute: 1),
        'X {{char}}',
      );
      // 未知值 3 不展开，pattern 仍是 /{{char}}/g，只匹配字面 {{char}}。
      expect(
        _run('Alice {{char}}', '/{{char}}/g', 'X', substitute: 3),
        'Alice X',
      );
    });
  });

  test('ST 1.19 depth=null 时不按 min/maxDepth 过滤', () {
    final config = DisplayRegexConfig(
      scripts: [
        const DisplayRegexScript(
          id: 'depth',
          name: 'depth',
          findRegex: '/a/g',
          replaceString: '1',
          placement: [regexPlacementAiOutput],
          markdownOnly: true,
          minDepth: 1,
          maxDepth: 2,
        ),
      ],
    );
    String apply(int? depth) => config.apply(
      'a',
      placement: regexPlacementAiOutput,
      depth: depth,
      characterName: 'Alice',
      userName: 'Bob',
    );
    expect(apply(null), '1');
    expect(apply(0), 'a');
    expect(apply(1), '1');
    expect(apply(3), 'a');
  });
}
