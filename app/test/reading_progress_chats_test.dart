import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/reading_progress.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/features/chats/chats_page.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

ReadingProgress _record({
  required String baseUrl,
  required String account,
  required String avatar,
  required String chat,
  required int floor,
  required int savedAt,
  bool stable = true,
}) => ReadingProgress(
  baseUrl: baseUrl,
  account: account,
  avatar: avatar,
  chat: chat,
  floorIndex: floor,
  sendDate: 'date-$floor',
  isUser: false,
  swipeId: 0,
  contentVersion: 'v-$floor',
  viewedSwipe: 0,
  viewedContentVersion: 'v-$floor',
  stableIdentity: stable,
  anchorFraction: 0.2,
  totalFloors: 20,
  fetchedAt: 10,
  savedAt: savedAt,
);

const _aliceCard = CharacterCard(
  avatar: 'alice.png',
  name: 'Alice',
  chat: 'chat1',
  dateLastChat: 100,
);
const _bobCard = CharacterCard(
  avatar: 'bob.png',
  name: 'Bob',
  chat: 'secret',
  dateLastChat: 90,
);

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  testWidgets('对话页只展示当前账号真实聊天，并可用继续阅读/最新回复入口打开', (tester) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('stgo_progress_chats_'),
    );
    addTearDown(() async {
      try {
        if (await dir!.exists()) await dir.delete(recursive: true);
      } on FileSystemException {
        // 测试结束回收临时数据库。
      }
    });
    final db = await tester.runAsync(
      () => AppDb.open(path: p.join(dir!.path, 'chats.db')),
    );
    addTearDown(() async => db!.close());
    const base = 'https://chat.example';
    final alice = StRepository(
      client: SillyTavernClient(baseUrl: base),
      db: db!,
      account: 'alice',
    );
    final bob = StRepository(
      client: SillyTavernClient(baseUrl: base),
      db: db,
      account: 'bob',
    );
    addTearDown(() {
      alice.client.close();
      bob.client.close();
    });
    await tester.runAsync(() async {
      await alice.saveReadingProgress(
        _record(
          baseUrl: base,
          account: 'alice',
          avatar: 'alice.png',
          chat: 'chat1',
          floor: 5,
          savedAt: 100,
        ),
      );
      await alice.saveReadingProgress(
        _record(
          baseUrl: base,
          account: 'alice',
          avatar: 'alice.png',
          chat: 'chat2',
          floor: 11,
          savedAt: 200,
          stable: false,
        ),
      );
      await bob.saveReadingProgress(
        _record(
          baseUrl: base,
          account: 'bob',
          avatar: 'bob.png',
          chat: 'secret',
          floor: 2,
          savedAt: 300,
        ),
      );
      // 同账号但另一个规范化服务器：也不得显示在当前服务器列表。
      await db.saveReadingProgress(
        _record(
          baseUrl: 'https://other.example',
          account: 'alice',
          avatar: 'alice.png',
          chat: 'chat-other-server',
          floor: 1,
          savedAt: 400,
        ),
      );
    });

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(path: '/', builder: (_, _) => const ChatsPage()),
        GoRoute(
          path: '/chat',
          builder: (context, state) {
            final q = state.uri.queryParameters;
            return Scaffold(
              key: const ValueKey('fake-chat-page'),
              body: Text('chat=${q['chat']} latest=${q['latest'] ?? 'no'}'),
            );
          },
        ),
      ],
    );
    addTearDown(router.dispose);

    Future<void> pumpFor({
      required StRepository repo,
      required List<CharacterCard> cards,
    }) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            repositoryProvider.overrideWithValue(repo),
            charactersProvider.overrideWith((_) async => cards),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pumpAndSettle();
    }

    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpFor(repo: alice, cards: const [_aliceCard, _bobCard]);

    expect(find.text('最近阅读'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('recent-reading-alice.png-chat2')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('recent-reading-alice.png-chat1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('recent-reading-bob.png-secret')),
      findsNothing,
    );
    expect(find.textContaining('附近位置（原楼层可能已变化）'), findsOneWidget);
    expect(find.textContaining('读到第 6 楼 / 共 20 楼'), findsOneWidget);
    expect(find.text('secret'), findsNothing);
    expect(find.textContaining('other-server'), findsNothing);
    expect(tester.takeException(), isNull);

    // 搜索同时过滤最近阅读与全部对话。
    await tester.enterText(find.byType(TextField), 'chat2');
    await tester.pump();
    expect(
      find.byKey(const ValueKey('recent-reading-alice.png-chat2')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('recent-reading-alice.png-chat1')),
      findsNothing,
    );
    expect(find.text('Alice'), findsWidgets);
    await tester.enterText(find.byType(TextField), '');
    await tester.pump();

    // 继续阅读不带 latest；已读过的实际聊天才显示最新回复入口。
    final aliceTile = find.byKey(
      const ValueKey('recent-reading-alice.png-chat1'),
    );
    await tester.ensureVisible(aliceTile);
    await tester.tap(
      find.byKey(const ValueKey('recent-resume-alice.png-chat1')),
    );
    await tester.pumpAndSettle();
    expect(find.text('chat=chat1 latest=no'), findsOneWidget);
    router.pop();
    await tester.pumpAndSettle();

    await tester.ensureVisible(
      find.byKey(const ValueKey('recent-latest-alice.png-chat1')),
    );
    await tester.tap(
      find.byKey(const ValueKey('recent-latest-alice.png-chat1')),
    );
    await tester.pumpAndSettle();
    expect(find.text('chat=chat1 latest=1'), findsOneWidget);
    router.pop();
    await tester.pumpAndSettle();

    await tester.ensureVisible(
      find.byKey(const ValueKey('chat-latest-alice.png-chat1')),
    );
    await tester.tap(find.byKey(const ValueKey('chat-latest-alice.png-chat1')));
    await tester.pumpAndSettle();
    expect(find.text('chat=chat1 latest=1'), findsOneWidget);
    router.pop();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 切到另一已认证账号：同一数据库中的 alice 记录绝不能出现。
    await pumpFor(repo: bob, cards: const [_aliceCard, _bobCard]);
    expect(
      find.byKey(const ValueKey('recent-reading-bob.png-secret')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('recent-reading-alice.png-chat1')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('recent-reading-alice.png-chat2')),
      findsNothing,
    );
    expect(find.textContaining('读到第 3 楼 / 共 20 楼'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
