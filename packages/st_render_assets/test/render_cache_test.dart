import 'package:st_render_assets/st_render_assets.dart';
import 'package:test/test.dart';

void main() {
  DisplayRequest request(
    String raw, {
    String name = 'Alice',
    List<String> tags = defaultReaderTags,
    DisplayRegexConfig regex = const DisplayRegexConfig(),
    int swipe = 0,
  }) {
    return DisplayRequest(
      rawText: raw,
      name: name,
      characterName: name,
      depth: 0,
      readerTags: tags,
      regex: regex,
      swipeIndex: swipe,
      chatKey: 'chat-1',
    );
  }

  group('RenderCache', () {
    test('hit returns the same rendered result without recomputing', () {
      final cache = RenderCache(capacity: 8);
      final first = cache.render(request('<content>你好</content>'));
      final second = cache.render(request('<content>你好</content>'));
      expect(identical(first, second), isTrue);
      expect(cache.misses, 1);
      expect(cache.hits, 1);
      expect(cache.length, 1);
    });

    test(
      'renderWithKey reuses caller-provided request key without rehashing',
      () {
        final cache = RenderCache(capacity: 8);
        final a = request('<content>甲乙丙</content>');
        final b = request('<content>甲乙丙</content>');
        final key = computeRequestKey(a);
        final first = cache.renderWithKey(a, key);
        expect(cache.misses, 1);
        final second = cache.renderWithKey(b, key);
        expect(identical(first, second), isTrue);
        expect(cache.hits, 1);
        final third = cache.render(a);
        expect(identical(first, third), isTrue);
        expect(cache.hits, 2);
        expect(cache.length, 1);
        // 新的 key 仍按新输入正常写入并渲染。
        final changed = request('<content>甲乙丁</content>');
        final changedKey = computeRequestKey(changed);
        expect(changedKey, isNot(key));
        expect(cache.renderWithKey(changed, changedKey).text, '甲乙丁');
        expect(cache.misses, 2);
      },
    );

    test('evicts least recently used entries above capacity', () {
      final cache = RenderCache(capacity: 2);
      cache.render(request('<content>A</content>', name: 'a'));
      cache.render(request('<content>B</content>', name: 'b'));
      // 访问 A，使其成为最近使用；再插入 C 应淘汰 B。
      cache.render(request('<content>A</content>', name: 'a'));
      cache.render(request('<content>C</content>', name: 'c'));
      expect(cache.length, 2);
      final a = cache.render(request('<content>A</content>', name: 'a'));
      expect(a.text, 'A');
      expect(cache.hits, 2);
      cache.render(request('<content>B</content>', name: 'b'));
      expect(cache.misses, 4);
    });

    test('input changes produce distinct entries and fresh results', () {
      final cache = RenderCache(capacity: 8);
      final base = cache.render(request('<content>猫</content>'));
      final tags = cache.render(
        request('<content>猫</content>', tags: const ['narrative']),
      );
      final name = cache.render(request('<content>猫</content>', name: 'Bob'));
      final swipe = cache.render(request('<content>猫</content>', swipe: 1));
      final regex = cache.render(
        request(
          '<content>猫</content>',
          regex: const DisplayRegexConfig(
            scripts: [
              DisplayRegexScript(
                id: 'r',
                name: 'r',
                findRegex: '/猫/g',
                replaceString: '狗',
                markdownOnly: true,
              ),
            ],
          ),
        ),
      );
      expect(base.text, '猫');
      expect(tags.missingBody, isTrue);
      expect(name.text, '猫');
      expect(swipe.text, '猫');
      expect(regex.text, '狗');
      expect(cache.length, 5);
      expect(cache.hits, 0);
    });

    test('retainOnly drops off-window floors and keeps visible ones', () {
      final cache = RenderCache(capacity: 16);
      final a = request('<content>A</content>', name: 'a');
      final b = request('<content>B</content>', name: 'b');
      cache.render(a);
      cache.render(b);
      cache.retainOnly({computeRequestKey(a)});
      expect(cache.length, 1);
      expect(cache.render(a).text, 'A');
      expect(cache.hits, 1);
      expect(cache.render(b).text, 'B');
      expect(cache.misses, 3);
    });

    test('seed restores persisted results on hit statistics without blocking misses', () {
      final cache = RenderCache(capacity: 8);
      final key = computeRequestKey(request('<content>恢复正文</content>'));
      const restored = DisplayResult(
        text: '恢复正文',
        mode: DisplayRenderMode.markdown,
        cacheKey: 'persisted-key',
      );
      expect(cache.seed(key, restored), isTrue);
      expect(cache.length, 1);
      expect(cache.hits, 0);
      expect(cache.misses, 0);

      final first = cache.renderWithKey(
        request('<content>恢复正文</content>'),
        key,
      );
      expect(identical(first, restored), isTrue);
      expect(cache.hits, 1);
      expect(cache.misses, 0);

      const replacement = DisplayResult(
        text: '不应覆盖',
        mode: DisplayRenderMode.html,
        cacheKey: 'other-key',
      );
      expect(cache.seed(key, replacement), isFalse);
      expect(identical(cache.peek(key), restored), isTrue);
    });

    test('seed evicts oldest persisted entries above capacity without touching new ones', () {
      final cache = RenderCache(capacity: 2);
      final a = request('<content>A</content>', name: 'a');
      final b = request('<content>B</content>', name: 'b');
      final c = request('<content>C</content>', name: 'c');
      final keyA = computeRequestKey(a);
      final keyB = computeRequestKey(b);
      final keyC = computeRequestKey(c);
      DisplayResult result(String text) => DisplayResult(
        text: text,
        mode: DisplayRenderMode.markdown,
        cacheKey: 'k$text',
      );

      expect(cache.seed(keyA, result('A')), isTrue);
      expect(cache.seed(keyB, result('B')), isTrue);
      expect(cache.seed(keyC, result('C')), isTrue);
      expect(cache.length, 2);
      expect(cache.peek(keyA), isNull);
      expect(cache.peek(keyB)?.text, 'B');
      expect(cache.peek(keyC)?.text, 'C');
      expect(cache.hits, 0);
      expect(cache.misses, 0);
    });

    test('字段边界出现分隔符时不同请求仍使用不同缓存项', () {
      DisplayRequest user(String raw, String name) => DisplayRequest(
        rawText: raw,
        name: name,
        characterName: 'Alice',
        userName: 'You',
        isUser: true,
        depth: 0,
        chatKey: 'chat-1',
      );
      final a = user('Hello', 'a|b');
      final b = user('Hello|a', 'b');
      final cache = RenderCache(capacity: 8);

      expect(cache.render(a).text, 'Hello');
      expect(
        cache.render(b).text,
        'Hello|a',
        reason: '旧的 | 拼接会让 a 的 name 与 b 的 rawText 发生歧义并返回错误缓存',
      );
      expect(computeRequestKey(a), isNot(equals(computeRequestKey(b))));
      expect(cache.misses, 2);
    });

    test('显示正则替换文本与 trimStrings 的边界不得产生相同请求 key', () {
      DisplayRegexScript script(String replace, List<String> trim) =>
          DisplayRegexScript(
            id: 'r',
            name: 'r',
            findRegex: '/(.+)/',
            replaceString: replace,
            trimStrings: trim,
            markdownOnly: true,
          );
      final withTrim = request(
        '<content>PT:Q</content>',
        regex: DisplayRegexConfig(
          scripts: [
            script(r'$1', const ['T:Q']),
          ],
        ),
      );
      final withLiteralSuffix = request(
        '<content>PT:Q</content>',
        regex: DisplayRegexConfig(
          scripts: [
            script(r'$1:T', const ['Q']),
          ],
        ),
      );
      final cache = RenderCache(capacity: 8);

      expect(cache.render(withTrim).text, 'P');
      expect(
        cache.render(withLiteralSuffix).text,
        'PT::T',
        reason: 'replaceString 与 trimStrings 的 : 拼接歧义不得复用另一规则的缓存',
      );
      expect(
        computeRequestKey(withTrim),
        isNot(equals(computeRequestKey(withLiteralSuffix))),
      );
      expect(cache.misses, 2);
    });

    test('lookup 刷新 LRU 且只统计命中，不重新渲染未命中项', () {
      final first = request('<content>FIRST</content>');
      final second = request('<content>SECOND</content>');
      final cache = RenderCache(capacity: 2);
      final firstKey = computeRequestKey(first);
      final secondKey = computeRequestKey(second);

      final firstResult = renderDisplay(first);
      expect(cache.lookup(firstKey), isNull);
      expect(cache.misses, 1);
      expect(cache.storeComputed(firstKey, firstResult), isTrue);
      expect(cache.lookup(firstKey), same(firstResult));
      expect(cache.hits, 1);

      cache.seed(secondKey, renderDisplay(second));
      expect(cache.lookup(firstKey), same(firstResult));
      expect(cache.keys.toList(), [secondKey, firstKey]);
      expect(cache.misses, 1);
      expect(cache.hits, 2);
    });

    test('storeComputed 不覆盖已经命中或注入的结果', () {
      final sample = request('<content>SAME_KEY</content>');
      final key = computeRequestKey(sample);
      final seeded = renderDisplay(sample);
      final late = renderDisplay(request('<content>LATE_DIFFERENT</content>'));
      final cache = RenderCache(capacity: 2);

      expect(cache.storeComputed(key, seeded), isTrue);
      expect(cache.storeComputed(key, late), isFalse);
      expect(cache.peek(key), same(seeded));
      expect(cache.length, 1);
    });
  });
}
