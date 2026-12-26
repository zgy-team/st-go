import 'package:st_render_assets/st_render_assets.dart';
import 'package:test/test.dart';

DisplayRegexScript _script({
  required String find,
  required String replace,
  required List<int> placement,
  int? minDepth,
  int? maxDepth,
}) {
  return DisplayRegexScript(
    id: find,
    name: find,
    findRegex: '/$find/g',
    replaceString: replace,
    placement: placement,
    markdownOnly: true,
    minDepth: minDepth,
    maxDepth: maxDepth,
  );
}

void main() {
  group('DisplayRequest placement override', () {
    test(
      'explicit placement selects matching regex scripts for AI messages',
      () {
        final regex = DisplayRegexConfig(
          scripts: [
            _script(
              find: 'hello',
              replace: 'USER_ALLOWED',
              placement: [regexPlacementUserInput],
            ),
            _script(
              find: 'hello',
              replace: 'AI_ALLOWED',
              placement: [regexPlacementAiOutput],
            ),
          ],
        );
        final result = renderDisplay(
          DisplayRequest(
            rawText: '<content>hello</content>',
            name: 'Mira',
            characterName: 'Mira',
            depth: 0,
            placement: regexPlacementUserInput,
            regex: regex,
          ),
        );
        expect(result.text, 'USER_ALLOWED');
        expect(result.text, isNot(contains('AI_ALLOWED')));
      },
    );

    test('explicit slash-command placement overrides the isUser default', () {
      final regex = DisplayRegexConfig(
        scripts: [
          _script(
            find: 'run',
            replace: 'SLASH_ONLY',
            placement: [regexPlacementSlashCommand],
          ),
          _script(
            find: 'run',
            replace: 'USER_ONLY',
            placement: [regexPlacementUserInput],
          ),
        ],
      );
      final result = renderDisplay(
        DisplayRequest(
          rawText: 'run',
          name: 'You',
          characterName: 'Mira',
          isUser: true,
          placement: regexPlacementSlashCommand,
          regex: regex,
        ),
      );
      expect(result.text, 'SLASH_ONLY');
    });

    test('explicit placement drives depth filtering and render cache keys', () {
      final regex = DisplayRegexConfig(
        scripts: [
          _script(
            find: 'hi',
            replace: 'DEPTH_OK',
            placement: [regexPlacementUserInput],
            minDepth: 0,
            maxDepth: 0,
          ),
        ],
      );
      DisplayRequest request(int depth) => DisplayRequest(
        rawText: '<content>hi</content>',
        name: 'Mira',
        characterName: 'Mira',
        depth: depth,
        placement: regexPlacementUserInput,
        regex: regex,
      );
      expect(renderDisplay(request(0)).text, 'DEPTH_OK');
      expect(renderDisplay(request(1)).text, 'hi');
      // 显式 placement 与推导 placement 对同一输入必须共享同一缓存身份；
      // depth 是否进入 key 由该 placement 的深度过滤脚本决定。
      expect(
        computeRequestKey(request(0)),
        isNot(equals(computeRequestKey(request(1)))),
      );
    });
  });
}
