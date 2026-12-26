import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/app/app.dart';
import 'package:st_go/app/router.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/notification_links.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/core/sync_coordinator.dart';
import 'package:st_go/features/reader/chat_image.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:st_render_assets/st_render_assets.dart';

class _NoopNotificationLinks extends NotificationLinks {
  @override
  void listen(void Function(NotificationTarget target) onOpen) {}

  @override
  Future<NotificationTarget?> takePending() async => null;
}

class _SignedInSession extends SessionNotifier {
  _SignedInSession(this.client);

  final SillyTavernClient client;

  @override
  SessionState build() =>
      SessionState(client: client, baseUrl: 'https://st.test', handle: 'alice');
}

class _ChatClient extends SillyTavernClient {
  _ChatClient() : super(baseUrl: 'https://st.test');

  Future<List<ChatMessage>> Function(String avatar, String chat)? onChat;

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
  }) async => onChat?.call(avatar, chat) ?? const [];
}

ChatMessage _message(String text) {
  final mes = '<content>$text</content>';
  return ChatMessage(
    index: 0,
    name: 'Alice',
    isUser: false,
    sendDate: '2026-12-25 10:00:00',
    mes: mes,
    swipeId: 0,
    swipes: [mes],
    raw: {
      'name': 'Alice',
      'is_user': false,
      'send_date': '2026-12-25 10:00:00',
      'mes': mes,
      'swipe_id': 0,
      'swipes': [mes],
    },
  );
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  required String reason,
  Duration step = const Duration(milliseconds: 20),
  int maxPumps = 250,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    await tester.pump(step);
    if (condition()) return;
  }
  fail('等待超时：$reason');
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  testWidgets('GoRouter 同页切换聊天目标会加载新聊天且草稿仍属旧聊天', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-route-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _ChatClient();
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final imageCache = ChatImageCache(
      scope: 'test',
      fetch: client.fetchChatImage,
    );
    client.onChat = (avatar, chat) async => [
      _message(avatar == 'alice.png' ? 'Alice 旧聊天正文' : 'Bob 新聊天正文'),
    ];
    final session = _SignedInSession(client);

    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDbProvider.overrideWithValue(db),
            sessionProvider.overrideWith(() => session),
            repositoryProvider.overrideWithValue(repo),
            syncCoordinatorProvider.overrideWithValue(coordinator),
            chatImageCacheProvider.overrideWithValue(imageCache),
            charactersProvider.overrideWith(
              (ref) async => const <CharacterCard>[],
            ),
            displayRegexProvider.overrideWith(
              (ref) async => const DisplayRegexConfig(),
            ),
            notificationLinksProvider.overrideWithValue(
              _NoopNotificationLinks(),
            ),
          ],
          child: const StGoApp(),
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(StGoApp)),
      );
      final router = container.read(routerProvider);

      router.go('/chat?avatar=alice.png&chat=chat1');
      await _pumpUntil(
        tester,
        () => find
            .textContaining('Alice 旧聊天正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首个聊天加载',
      );
      final composer = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.hintText == '输入消息…' &&
            w.controller != null,
      );
      expect(composer, findsOneWidget);
      await tester.enterText(composer, 'alice 草稿');
      await tester.pump(const Duration(milliseconds: 450));
      final saved = await tester.runAsync(
        () => repo.loadDraft('alice.png', 'chat1'),
      );
      expect(saved?.text, 'alice 草稿');

      // 同一路径仅查询参数改变时，GoRouter 复用页面键；阅读器必须切到新目标，
      // 不能把旧聊天的正文留在新标题下。
      router.go('/chat?avatar=bob.png&chat=chat2');
      await _pumpUntil(
        tester,
        () => find
            .textContaining('Bob 新聊天正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '第二个聊天加载',
      );
      expect(find.text('chat2'), findsOneWidget);
      expect(
        find.textContaining('Alice 旧聊天正文', findRichText: true),
        findsNothing,
      );
      expect(
        tester.widget<TextField>(composer).controller?.text,
        isEmpty,
        reason: '旧聊天草稿不能显示在新聊天的输入框',
      );
      final oldDraft = await tester.runAsync(
        () => repo.loadDraft('alice.png', 'chat1'),
      );
      expect(oldDraft?.text, 'alice 草稿');
      final newDraft = await tester.runAsync(
        () => repo.loadDraft('bob.png', 'chat2'),
      );
      expect(newDraft, isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      imageCache.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });
}
