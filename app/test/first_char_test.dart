import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_go/core/avatar.dart';
import 'package:st_go/core/avatar_cache.dart';
import 'package:st_go/core/format.dart';
import 'package:st_go/features/chats/chats_page.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

void main() {
  group('firstChar', () {
    test('keeps existing empty and plain text behavior', () {
      expect(firstChar(''), '?');
      expect(firstChar('   '), '?');
      expect(firstChar('  Alice'), 'A');
      expect(firstChar('小助手'), '小');
    });

    test('does not split an emoji surrogate pair', () {
      expect(firstChar('😀角色'), '😀');
      expect(firstChar('✨小助手'), '✨');
    });

    test('keeps a complete combining sequence', () {
      expect(firstChar('e\u0301clair'), 'e\u0301');
    });

    test('takes the first grapheme cluster for flags and ZWJ emoji', () {
      expect(firstChar('🇨🇳中国'), '🇨🇳');
      expect(firstChar('👨‍👩‍👧家庭'), '👨‍👩‍👧');
    });
  });

  testWidgets('CharacterAvatar fallback renders a complete emoji initial', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          avatarCacheProvider.overrideWithValue(AvatarCache((_) async => null)),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: CharacterAvatar(avatar: 'smile.png', name: '😀角色'),
          ),
        ),
      ),
    );
    await tester.pump();

    final avatarText = find.descendant(
      of: find.byType(CircleAvatar),
      matching: find.byType(Text),
    );
    expect(avatarText, findsOneWidget);
    expect(tester.widget<Text>(avatarText).data, '😀');
  });

  testWidgets('ChatsPage list tile keeps an emoji name initial intact', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          charactersProvider.overrideWith(
            (ref) async => const [
              CharacterCard(avatar: 'smile.png', name: '😀角色'),
            ],
          ),
        ],
        child: const MaterialApp(home: ChatsPage()),
      ),
    );
    await tester.pumpAndSettle();

    final initial = find.descendant(
      of: find.byType(CircleAvatar),
      matching: find.byType(Text),
    );
    expect(initial, findsOneWidget);
    expect(tester.widget<Text>(initial).data, '😀');
    expect(find.text('😀角色'), findsOneWidget);
  });
}
