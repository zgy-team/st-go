import 'package:st_render_assets/st_render_assets.dart';
import 'package:test/test.dart';

void main() {
  group('parseReaderTags', () {
    test('accepts common separators and angle brackets', () {
      expect(parseReaderTags('content, <narrative>；dialogue'), [
        'content',
        'narrative',
        'dialogue',
      ]);
      expect(parseReaderTags('Content content'), ['content']);
    });

    test('rejects empty, dangerous and malformed names', () {
      expect(parseReaderTags('   '), isNull);
      expect(parseReaderTags('content, think'), isNull);
      expect(parseReaderTags('script'), isNull);
      expect(parseReaderTags('bad<tagname'), isNull);
      expect(parseReaderTags('a' * 25), isNull);
    });
  });

  group('projectReaderText', () {
    test('projects selected tags and drops thought blocks', () {
      const raw =
          '<content>你好<think>秘密</think><bbi_image prompt="x">prompt</bbi_image>！</content>';
      expect(
        projectReaderText(raw),
        '<content>你好<div data-bbi-slot=""></div>！</content>',
      );
    });

    test('keeps scaffold only at top level for thought tags', () {
      const raw =
          '<think>想</think><content>正文</content><reasoning>r</reasoning>';
      expect(
        projectReaderText(raw),
        '<think></think><content>正文</content><reasoning></reasoning>',
      );
    });

    test('returns null when selected body is missing or empty', () {
      expect(projectReaderText('只有正文'), isNull);
      expect(projectReaderText('<content>  </content>'), isNull);
      expect(
        projectReaderText(
          '<think>秘密</think><content><think>x</think></content>',
        ),
        isNull,
      );
    });

    test('ignores tags inside fenced code, inline code and comments', () {
      const raw = '''
<content>
```html
<content>假</content>
```
行内 `<content>假</content>` 和 <!-- <content>假</content> --> 结束
</content>
<content>第二段</content>''';
      final out = projectReaderText(raw)!;
      expect(out, contains('```html\n<content>假</content>\n```'));
      expect(out, contains('行内 `<content>假</content>`'));
      expect(out, contains('第二段'));
      expect(out.indexOf('第二段'), greaterThan(out.indexOf('结束')));
    });

    test('supports nested selected tags and custom tags', () {
      const raw =
          '<content><narrative>外层<content>内层</content>尾</narrative></content>';
      expect(
        projectReaderText(raw, tags: const ['content', 'narrative']),
        '<content><narrative>外层<content>内层</content>尾</narrative></content>',
      );
      expect(
        projectReaderText(
          '<narrative>自定义</narrative><content>默认</content>',
          tags: const ['narrative'],
        ),
        '<narrative>自定义</narrative>',
      );
    });

    test('drops script/style/iframe raw content', () {
      const raw =
          '<content>前<script>alert(1)</script>中<style>body{}</style>后<iframe src="x">坏</iframe>尾</content>';
      expect(projectReaderText(raw), '<content>前中后尾</content>');
    });

    test('unwraps tags and separates adjacent selected tags', () {
      const raw =
          '<content>第一段</content><content>第二段</content><think>隐藏</think>';
      final out = unwrapReaderTags(raw, const ['content']);
      expect(out, contains('第一段\n\n'));
      expect(out, contains('第二段'));
      expect(out, isNot(contains('<content>')));
      expect(out, isNot(contains('<think>')));
    });

    test('handles unclosed selected tag at end of input', () {
      expect(projectReaderText('<content>未闭合正文'), isNull);
    });

    test('unwrap 复用标签模式并跨 LRU 容量保持结果一致', () {
      for (var i = 0; i < 40; i++) {
        final tag = 't$i';
        final raw = '<$tag>a</$tag><$tag>b</$tag><think>hidden</think>x';
        expect(unwrapReaderTags(raw, [tag]), 'a\n\nbhiddenx');
        expect(
          unwrapReaderTags(raw, [tag.toUpperCase()]),
          'a\n\nbhiddenx',
          reason: '标签大小写归一后应命中同一缓存结果',
        );
      }
      // 超出 32 个缓存项后，最早的模式被淘汰并可重新计算。
      expect(
        unwrapReaderTags('<t0>a</t0><t0>b</t0><think>h</think>', ['t0']),
        'a\n\nbh',
      );
    });
  });

  group('DisplayRegexConfig', () {
    DisplayRegexScript script({
      String find = '/(cat)/gi',
      String replace = r'[dog:$1]',
      List<String> trim = const [],
      List<int> placement = const [regexPlacementAiOutput],
      bool markdownOnly = true,
      bool promptOnly = false,
      bool disabled = false,
      int? minDepth,
      int? maxDepth,
      int substituteRegex = 0,
    }) {
      return DisplayRegexScript(
        id: find,
        name: 't',
        findRegex: find,
        replaceString: replace,
        trimStrings: trim,
        placement: placement,
        markdownOnly: markdownOnly,
        promptOnly: promptOnly,
        disabled: disabled,
        minDepth: minDepth,
        maxDepth: maxDepth,
        substituteRegex: substituteRegex,
      );
    }

    test('parses ST settings shapes and disabledExtensions', () {
      final config = DisplayRegexConfig.fromSettings({
        'extension_settings': {
          'disabledExtensions': [],
          'regex': [
            {
              'id': 'r1',
              'findRegex': '/a/g',
              'replaceString': 'b',
              'placement': [2],
              'markdownOnly': true,
            },
          ],
        },
      });
      expect(config.scripts, hasLength(1));
      expect(
        config.apply(
          'aaa',
          placement: 2,
          depth: 0,
          characterName: 'C',
          userName: 'U',
        ),
        'bbb',
      );
      final disabled = DisplayRegexConfig.fromSettings({
        'extension_settings': {
          'disabledExtensions': ['regex'],
          'regex': [
            {
              'id': 'r1',
              'findRegex': '/a/g',
              'replaceString': 'b',
              'markdownOnly': true,
            },
          ],
        },
      });
      expect(
        disabled.apply(
          'a',
          placement: 2,
          depth: 0,
          characterName: 'C',
          userName: 'U',
        ),
        'a',
      );
    });

    test('filters markdownOnly, promptOnly, placement and depth', () {
      final config = DisplayRegexConfig(
        scripts: [
          script(find: '/a/g', replace: '1', markdownOnly: false),
          script(find: '/b/g', replace: '2', promptOnly: true),
          script(
            find: '/c/g',
            replace: '3',
            placement: [regexPlacementUserInput],
          ),
          script(find: '/d/g', replace: '4', minDepth: 1, maxDepth: 2),
          script(find: '/e/g', replace: '5', disabled: true),
          script(find: '/f/g', replace: '6'),
        ],
      );
      String run(int placement, int depth, String input) => config.apply(
        input,
        placement: placement,
        depth: depth,
        characterName: 'C',
        userName: 'U',
      );
      expect(run(2, 0, 'abcdef'), 'abcde6');
      expect(run(2, 1, 'abcdef'), 'abc4e6');
      expect(run(2, 3, 'abcdef'), 'abcde6');
      expect(run(1, 0, 'abcdef'), 'ab3def');
    });

    test('replaces captures, trims strings and substitutes macros', () {
      final s = script(
        find: r'/(\w+)-([0-9]+)/g',
        replace: r'{{char}}/{{user}}:$2-$1',
        trim: ['X'],
      );
      final out = applyDisplayRegexScript(
        'foo-12X bar-3',
        s,
        characterName: '爱丽丝',
        userName: '我',
      );
      expect(out, '爱丽丝/我:12-fooX 爱丽丝/我:3-bar');
    });

    test('supports named groups and {{match}}; keeps \$\$ literal', () {
      final s = script(
        find: r'/(?<word>\w+)/g',
        replace: r'[$<word>|$$|{{match}}]',
        trim: ['o'],
      );
      final out = applyDisplayRegexScript(
        'foo boo',
        s,
        characterName: 'C',
        userName: 'U',
      );
      expect(out, r'[f|$$|f] [b|$$|b]');
    });

    test('substituteRegex=2 escapes regex metacharacters in names', () {
      final s = script(find: '/{{char}}/g', replace: 'X', substituteRegex: 2);
      expect(
        applyDisplayRegexScript(
          'A.B AxB',
          s,
          characterName: 'A.B',
          userName: 'U',
        ),
        'X AxB',
      );
    });

    test('invalid regex is skipped safely', () {
      final s = script(find: '/[/g', replace: 'X');
      expect(
        applyDisplayRegexScript('abc', s, characterName: 'C', userName: 'U'),
        'abc',
      );
    });

    test('global flag controls single vs all replacement', () {
      expect(
        applyDisplayRegexScript(
          'aaa',
          script(find: '/a/', replace: 'b'),
          characterName: 'C',
          userName: 'U',
        ),
        'baa',
      );
      expect(
        applyDisplayRegexScript(
          'aaa',
          script(find: '/a/', replace: 'b'),
          characterName: 'C',
          userName: 'U',
        ),
        'baa',
      );
      expect(
        applyDisplayRegexScript(
          'aaa',
          script(find: '/a/g', replace: 'b'),
          characterName: 'C',
          userName: 'U',
        ),
        'bbb',
      );
    });
  });

  group('HTML sanitizer', () {
    test('removes scripts, event handlers and forms while keeping safe inline presentation', () {
      const raw =
          '<p onclick="evil()">Hi <b style="color:red">bold</b><script>alert(1)</script><form><input value="x"></form><img src="http://evil/x.png"></p>';
      final clean = sanitizeHtml(raw);
      expect(clean, '<p>Hi <b style="color: red">bold</b></p>');
      expect(clean, isNot(contains('onclick')));
      expect(clean, isNot(contains('script')));
      expect(clean, isNot(contains('img')));
    });

    test('escapes stray markup and auto-closes open tags', () {
      expect(sanitizeHtml('<div><b>hi'), '<div><b>hi</b></div>');
      expect(sanitizeHtml('1 < 2 & 3 > 2'), '1 &lt; 2 &amp; 3 &gt; 2');
      expect(sanitizeHtml('<a href="javascript:alert(1)">x</a>'), '<a>x</a>');
    });

    test('drops dangerous containers including nested content', () {
      const raw =
          '<p>a</p><svg><script>x</script><text>bad</text></svg><p>b</p>';
      expect(sanitizeHtml(raw), '<p>a</p><p>b</p>');
    });

    test('documents projection isolates interactive and preserves static body', () {
      const interactive = '```html\n<div>hi</div><script>evil()</script>\n```';
      final projected = projectDocuments(
        interactive,
        (source) => '\n\n> $omittedDocument\n\n',
      );
      expect(projected, contains(omittedDocument));
      expect(projected, isNot(contains('evil()')));

      const full =
          '```html\n<!doctype html><html><body><p>ok</p><script>x</script></body></html>\n```';
      final out = projectDocuments(full, (source) {
        final body = passiveDocumentBody(source);
        return '<div class="st-document">${sanitizeHtml(body)}</div>';
      });
      expect(out, contains('<div class="st-document"><p>ok</p></div>'));
      expect(out, isNot(contains('<script')));
    });
  });

  group('renderDisplay', () {
    test('projects body, applies regex and unwraps reader tags', () {
      final regex = DisplayRegexConfig(
        scripts: const [
          DisplayRegexScript(
            id: 'r',
            name: 'rename',
            findRegex: '/世界/g',
            replaceString: '世界（改）',
            placement: [regexPlacementAiOutput],
            markdownOnly: true,
          ),
        ],
      );
      final result = renderDisplay(
        DisplayRequest(
          rawText: '<content>你好，世界<think>不该出现</think></content>',
          name: 'Alice',
          characterName: 'Alice',
          depth: 0,
          regex: regex,
        ),
      );
      expect(result.missingBody, isFalse);
      expect(result.text, '你好，世界（改）');
      expect(result.mode, DisplayRenderMode.markdown);
    });

    test('missing content returns neutral hint without raw fallback', () {
      final result = renderDisplay(
        const DisplayRequest(
          rawText: '<narrative>只有别处</narrative>秘密原文',
          name: 'Alice',
          characterName: 'Alice',
          depth: 0,
        ),
      );
      expect(result.missingBody, isTrue);
      expect(result.text, missingBodyHint);
      expect(result.text, isNot(contains('秘密原文')));
    });

    test('user messages are not body-projected', () {
      final result = renderDisplay(
        const DisplayRequest(
          rawText: '我输入的 <content>原样</content> 文本',
          name: '你',
          characterName: 'Alice',
          isUser: true,
        ),
      );
      expect(result.missingBody, isFalse);
      expect(result.text, contains('原样'));
    });

    test('hides bbi image prompts and leaves slot', () {
      final result = renderDisplay(
        const DisplayRequest(
          rawText:
              '<content>前<bbi_image prompt="cat">一只猫</bbi_image>后</content>',
          name: 'Alice',
          characterName: 'Alice',
          depth: 0,
        ),
      );
      expect(result.text, isNot(contains('一只猫')));
      expect(result.text, isNot(contains('bbi_image')));
      expect(result.text, contains('data-bbi-slot'));
      // 残缺 BBI 块的提示正文不可见；不能只删开标签而泄漏后面的 prompt。
      expect(hideImageTagPrompt('a<bbi_image>未闭合'), 'a');
    });

    test('hides mixed-case bbi image prompts and leaves slot', () {
      // 配图标签的正则一直忽略大小写，快速路径不能只认小写，
      // 否则电脑端发来的大写/混合大小写标签会把 prompt 文本漏到正文。
      final result = renderDisplay(
        const DisplayRequest(
          rawText:
              '<content>前<BBI_IMAGE prompt="cat">一只猫</BBI_IMAGE>'
              '<bBi_Image prompt="dog">HIDDEN_DOG</bBi_Image>后</content>',
          name: 'Alice',
          characterName: 'Alice',
          depth: 0,
        ),
      );
      expect(result.text, isNot(contains('一只猫')));
      expect(result.text, isNot(contains('HIDDEN_DOG')));
      expect(result.text, isNot(contains('bbi_image')));
      expect('data-bbi-slot'.allMatches(result.text).length, 2);
      expect(result.text, contains('前'));
      expect(result.text, contains('后'));

      expect(
        hideImageTagPrompt(
          'a<BBI_IMAGE prompt="x">HIDDEN</BBI_IMAGE>b<bBi_Image>未闭合',
        ),
        'a<div data-bbi-slot=""></div>b',
      );

      // 用户/系统楼不经过正文标签投影，大小写漏判会直接把 prompt 文本显示出来。
      final userResult = renderDisplay(
        const DisplayRequest(
          rawText:
              '前<BBI_IMAGE prompt="cat">HIDDEN_USER</BBI_IMAGE>'
              '<bBi_Image prompt="dog">HIDDEN_USER_DOG</bBi_Image>后',
          name: '你',
          characterName: 'Alice',
          isUser: true,
        ),
      );
      expect(userResult.text, isNot(contains('HIDDEN_USER')));
      expect(userResult.text, isNot(contains('HIDDEN_USER_DOG')));
      expect('data-bbi-slot'.allMatches(userResult.text).length, 2);
    });

    test('renders HTML message safely and drops script', () {
      final result = renderDisplay(
        const DisplayRequest(
          rawText: '<content><div onclick="x()">你好<script>alert(1)</script></div></content>',
          name: 'Alice',
          characterName: 'Alice',
          depth: 0,
        ),
      );
      expect(result.mode, DisplayRenderMode.html);
      expect(result.text, '<div>你好</div>');
    });

    test('CRLF 交互文档围栏经真实渲染入口被隔离而非执行', () {
      const regex = DisplayRegexConfig(
        scripts: [
          DisplayRegexScript(
            id: 'inject',
            name: 'inject',
            findRegex: '/EVIL/g',
            replaceString: '<script>evil()</script>',
            placement: [regexPlacementAiOutput],
            markdownOnly: true,
          ),
        ],
      );
      for (var i = 0; i < 3; i++) {
        final result = renderDisplay(
          const DisplayRequest(
            rawText: '<content>前\n```html\r\n<div>hi</div>EVIL\r\n```\r\n后</content>',
            name: 'Alice',
            characterName: 'Alice',
            depth: 0,
            regex: regex,
          ),
        );
        expect(result.missingBody, isFalse);
        expect(result.text, contains(omittedDocument));
        expect(result.text, isNot(contains('evil()')));
        expect(result.text, isNot(contains('<div>')));
      }
    });

    test('markdown without HTML keeps formatting', () {
      final result = renderDisplay(
        const DisplayRequest(
          rawText: '<content>**粗体** 与 `code`</content>',
          name: 'Alice',
          characterName: 'Alice',
          depth: 0,
        ),
      );
      expect(result.mode, DisplayRenderMode.markdown);
      expect(result.text, contains('**粗体**'));
      expect(result.text, contains('`code`'));
    });

    test(
      'render key changes with content, swipe, tags, regex and keeps stable',
      () {
        final base = DisplayRequest(
          rawText: '<content>正文</content>',
          name: 'Alice',
          characterName: 'Alice',
          depth: 3,
          chatKey: 'c1',
          readerTags: const ['content'],
        );
        final a = renderDisplay(base);
        final b = renderDisplay(base);
        expect(a.cacheKey, b.cacheKey);
        expect(a.cacheKey, hasLength(16));

        final differentSwipe = renderDisplay(
          DisplayRequest(
            rawText: base.rawText,
            name: base.name,
            characterName: base.characterName,
            depth: 3,
            chatKey: 'c1',
            swipeIndex: 1,
          ),
        );
        expect(differentSwipe.cacheKey, isNot(a.cacheKey));

        final differentTags = renderDisplay(
          DisplayRequest(
            rawText: '<content>正文</content><narrative>旁白</narrative>',
            name: 'Alice',
            characterName: 'Alice',
            depth: 3,
            chatKey: 'c1',
            readerTags: const ['narrative'],
          ),
        );
        final worldTags = renderDisplay(
          DisplayRequest(
            rawText: '<content>正文</content><narrative>旁白</narrative>',
            name: 'Alice',
            characterName: 'Alice',
            depth: 3,
            chatKey: 'c1',
            readerTags: const ['content'],
          ),
        );
        expect(differentTags.cacheKey, isNot(worldTags.cacheKey));
        expect(differentTags.text, '旁白');

        final withRegex = renderDisplay(
          DisplayRequest(
            rawText: '<content>正文</content>',
            name: 'Alice',
            characterName: 'Alice',
            depth: 3,
            chatKey: 'c1',
            regex: const DisplayRegexConfig(
              scripts: [
                DisplayRegexScript(
                  id: 'x',
                  name: 'x',
                  findRegex: '/正文/g',
                  replaceString: '改变',
                  placement: [regexPlacementAiOutput],
                  markdownOnly: true,
                ),
              ],
            ),
          ),
        );
        expect(withRegex.text, '改变');
        expect(withRegex.cacheKey, isNot(a.cacheKey));
      },
    );

    test('computes depths only for non-system messages', () {
      final depths = computeDepths([
        (isSystem: false),
        (isSystem: true),
        (isSystem: false),
        (isSystem: false),
      ]);
      expect(depths, [2, null, 1, 0]);
    });

    test('render cache reuses entries, bounds LRU and prunes off-window', () {
      DisplayRequest req(String body, {String tags = 'content'}) =>
          DisplayRequest(
            rawText: body,
            name: 'Alice',
            characterName: 'Alice',
            depth: 0,
            chatKey: 'chat',
            readerTags: tags.split(','),
          );
      final cache = RenderCache(capacity: 2);
      final a = req('<content>A</content>');
      final b = req('<content>B</content>');
      final c = req('<content>C</content>');
      expect(cache.render(a).text, 'A');
      expect(cache.render(a).text, 'A');
      expect(cache.hits, 1);
      expect(cache.misses, 1);
      expect(cache.length, 1);
      expect(identical(cache.render(a), cache.render(a)), isTrue);

      // 达到容量后淘汰最久未用；再次请求会重新计算。
      cache.render(b);
      cache.render(c);
      expect(cache.length, 2);
      expect(cache.render(a).text, 'A');
      expect(cache.misses, 4);

      // 标签变化走新的 key，不复用旧投影结果。
      final custom = req('<content>A</content><main>M</main>', tags: 'main');
      expect(cache.render(custom).text, 'M');
      final kCustom = computeRequestKey(custom);
      expect(cache.keys, contains(kCustom));

      // 窗口外只保留当前窗口及缓冲。
      cache.retainOnly({kCustom});
      expect(cache.keys, [kCustom]);
      expect(cache.length, 1);
      expect(cache.render(a).text, 'A');
      expect(cache.misses, 6);
    });

    test(
      'depth only enters cache key when an effective regex filters depth',
      () {
        DisplayRequest req(
          int depth,
          DisplayRegexConfig regex, {
          bool isSystem = false,
        }) => DisplayRequest(
          rawText: '<content>A</content>',
          name: 'Alice',
          characterName: 'Alice',
          depth: depth,
          chatKey: 'chat',
          regex: regex,
          isSystem: isSystem,
        );
        DisplayRegexScript script({
          String id = 's',
          String find = '/A/g',
          String replace = '深',
          List<int> placement = const [regexPlacementAiOutput],
          bool markdownOnly = true,
          bool promptOnly = false,
          bool disabled = false,
          int? minDepth,
          int? maxDepth,
        }) => DisplayRegexScript(
          id: id,
          name: id,
          findRegex: find,
          replaceString: replace,
          placement: placement,
          markdownOnly: markdownOnly,
          promptOnly: promptOnly,
          disabled: disabled,
          minDepth: minDepth,
          maxDepth: maxDepth,
        );

        // 没有深度过滤的普通正则：追加新楼导致旧楼 depth 顺移，但输出无关。
        final plain = DisplayRegexConfig(
          scripts: [script(find: '/A/g', replace: 'B')],
        );
        final cache = RenderCache(capacity: 4);
        expect(cache.render(req(0, plain)).text, 'B');
        expect(cache.render(req(5, plain)).text, 'B');
        expect(cache.misses, 1);
        expect(cache.hits, 1);
        expect(
          computeRequestKey(req(0, plain)),
          computeRequestKey(req(5, plain)),
        );

        // 被禁用、仅 prompt、非 markdownOnly、其他 placement 的深度脚本不影响显示。
        final ignored = DisplayRegexConfig(
          scripts: [
            script(id: 'disabled', disabled: true, maxDepth: 0),
            script(id: 'prompt', promptOnly: true, maxDepth: 0),
            script(id: 'non-md', markdownOnly: false, maxDepth: 0),
            script(
              id: 'user',
              placement: const [regexPlacementUserInput],
              maxDepth: 0,
            ),
          ],
        );
        expect(
          computeRequestKey(req(0, ignored)),
          computeRequestKey(req(5, ignored)),
        );
        expect(renderDisplay(req(0, ignored)).text, 'A');

        // 生效的 maxDepth 才让 depth 进入 key，并真实改变输出。
        final bounded = DisplayRegexConfig(scripts: [script(maxDepth: 0)]);
        final newest = renderDisplay(req(0, bounded));
        final older = renderDisplay(req(1, bounded));
        expect(newest.text, '深');
        expect(older.text, 'A');
        expect(newest.cacheKey, isNot(older.cacheKey));
        expect(
          computeRequestKey(req(0, bounded)),
          isNot(computeRequestKey(req(1, bounded))),
        );

        // 系统消息按协议不参与 depth 过滤（脚本仍会应用），depth 变化不应使缓存失效。
        expect(
          computeRequestKey(req(0, bounded, isSystem: true)),
          computeRequestKey(req(1, bounded, isSystem: true)),
        );
        expect(renderDisplay(req(0, bounded, isSystem: true)).text, '深');
      },
    );

    test('minDepth 0/-1 filters nothing on floor depths and stays out of cache keys', () {
      DisplayRequest req(int depth, DisplayRegexConfig regex) => DisplayRequest(
        rawText: '<content>原始代号</content>',
        name: 'Alice',
        characterName: 'Alice',
        depth: depth,
        chatKey: 'chat',
        regex: regex,
      );
      DisplayRegexScript script({int? minDepth, int? maxDepth}) =>
          DisplayRegexScript(
            id: 'depth',
            name: 'depth',
            findRegex: '/原始代号/g',
            replaceString: '公开词',
            placement: const [regexPlacementAiOutput],
            markdownOnly: true,
            minDepth: minDepth,
            maxDepth: maxDepth,
          );

      // 非系统楼层 depth 为 0..n-1；minDepth 0 或 -1 对它们不构成过滤，
      // 电脑追加新楼不应让旧楼重新渲染或重新哈希整段正文。
      for (final minDep in [0, -1]) {
        final unbounded = DisplayRegexConfig(
          scripts: [script(minDepth: minDep)],
        );
        final newest = req(0, unbounded);
        final older = req(5, unbounded);
        expect(renderDisplay(newest).text, '公开词');
        expect(renderDisplay(older).text, '公开词');
        expect(
          computeRequestKey(newest),
          computeRequestKey(older),
          reason: 'minDepth=$minDep 对所有楼层输出相同，depth 不得进入请求 key',
        );
        final cache = RenderCache(capacity: 4);
        expect(cache.render(newest).text, '公开词');
        expect(cache.render(older).text, '公开词');
        expect(cache.misses, 1);
        expect(cache.hits, 1);
      }

      // 真正会过滤楼层的边界仍必须进入 key 并改变输出。
      final minOne = DisplayRegexConfig(scripts: [script(minDepth: 1)]);
      expect(renderDisplay(req(0, minOne)).text, '原始代号');
      expect(renderDisplay(req(1, minOne)).text, '公开词');
      expect(
        computeRequestKey(req(0, minOne)),
        isNot(computeRequestKey(req(1, minOne))),
      );
    });
  });
}
