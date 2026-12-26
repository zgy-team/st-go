import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/avatar_cache.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/core/sync_coordinator.dart';
import 'package:st_go/features/characters/character_detail_page.dart';
import 'package:st_go/features/reader/chat_image.dart';
import 'package:st_go/features/reader/reader_page.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

const _tinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

class _ReaderClient extends SillyTavernClient {
  _ReaderClient() : super(baseUrl: 'http://127.0.0.1:1');

  @override
  Future<Uint8List?> fetchChatImage(
    String path, {
    ChatImageRequest? request,
  }) async => null;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async =>
      const RemoteObserve(
        epoch: 'ep-1',
        serverVersion: '0.1.22',
        online: true,
        workerPresence: 'fresh',
        ready: true,
        jobs: [],
        chatVersion: 'v1',
      );

  @override
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) async => [
    ChatMessage(
      index: 0,
      name: 'Alice',
      isUser: false,
      sendDate: '2026-12-25 10:00:00',
      mes:
          '<content>可见正文 '
          '![外链](https://evil.invalid/p.png) '
          '![内嵌](data:image/png;base64,$_tinyPngBase64) '
          '**重点**</content>',
      swipeId: 0,
      swipes: const [],
      raw: const {},
    ),
  ];
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  String reason = 'condition',
}) async {
  for (var i = 0; i < 250; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (condition()) return;
  }
  fail('等待超时：$reason');
}

void main() {
  setUpAll(sqfliteFfiInit);

  testWidgets('角色详情开场白不加载外链/HTML/SVG 图片并保留安全格式', (tester) async {
    final card = CharacterCard(
      avatar: 'alice.png',
      name: 'Alice',
      firstMes:
          '<b>安全开场正文</b>\n\n'
          '![外链](https://evil.invalid/card.png)\n\n'
          '<img src="https://evil.invalid/card-html.png">\n\n'
          '<svg><text>EVIL_CARD_SVG</text></svg>',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          avatarCacheProvider.overrideWithValue(AvatarCache((_) async => null)),
          charactersProvider.overrideWith((ref) async => [card]),
          characterChatsProvider(card.avatar).overrideWith((ref) async => []),
        ],
        child: const MaterialApp(
          home: CharacterDetailPage(avatar: 'alice.png'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(Image), findsNothing);
    expect(
      find.byWidgetPredicate((w) => w.runtimeType.toString() == 'NetworkSvg'),
      findsNothing,
    );
    expect(find.text('[图片已屏蔽]'), findsOneWidget);
    expect(find.textContaining('安全开场正文', findRichText: true), findsOneWidget);
    expect(
      find.textContaining('EVIL_CARD_SVG', findRichText: true),
      findsNothing,
    );
  });

  testWidgets('ReaderPage 真实正文不加载 Markdown 外链或 data 图片，同步不受影响', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-safe-md-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _ReaderClient();
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(seconds: 30),
      backgroundInterval: const Duration(seconds: 30),
      queuePollInterval: const Duration(seconds: 30),
      repliedPollInterval: const Duration(seconds: 30),
    );
    final imageCache = ChatImageCache(
      scope: 'test',
      fetch: client.fetchChatImage,
    );
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            repositoryProvider.overrideWithValue(repo),
            syncCoordinatorProvider.overrideWithValue(coordinator),
            chatImageCacheProvider.overrideWithValue(imageCache),
          ],
          child: const MaterialApp(
            home: ReaderPage(avatar: 'alice.png', chat: 'chat1'),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('可见正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏正文',
      );
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.byType(Image), findsNothing);
      expect(
        find.byWidgetPredicate((w) => w.runtimeType.toString() == 'NetworkSvg'),
        findsNothing,
      );
      expect(find.text('[图片已屏蔽]'), findsNWidgets(2));
      expect(find.textContaining('重点', findRichText: true), findsWidgets);
    } finally {
      coordinator.dispose();
      imageCache.dispose();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });
}
