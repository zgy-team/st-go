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
  });
}
