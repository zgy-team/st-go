import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/device_profile.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/core/sync_coordinator.dart';
import 'package:st_go/features/reader/reader_page.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

class _FakeClient extends SillyTavernClient {
  _FakeClient() : super(baseUrl: 'http://127.0.0.1:1');

  Future<RemoteObserve> Function(RemoteTarget target)? onObserve;
  Future<List<ChatMessage>> Function(String avatar, String chat)? onChat;
  int chatCalls = 0;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async {
    final f = onObserve;
    if (f == null) {
      return const RemoteObserve(
        epoch: 'ep-1',
        serverVersion: '0.1.22',
        online: true,
        workerPresence: 'fresh',
        ready: true,
        jobs: [],
        chatVersion: 'v1',
      );
    }
    return f(target);
  }

  @override
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) {
    chatCalls++;
    final f = onChat;
    if (f == null) return Future.value(const []);
    return f(avatar, chat);
  }
}

ChatMessage _msg(int i) {
  final body = 'floor $i 的正文';
  final rawBody = '<content>$body</content>';
  final minute = i.toString().padLeft(2, '0');
  final date = '2026-12-26 10:$minute:00';
  final user = i.isOdd;
  final name = user ? 'You' : 'Alice';
  return ChatMessage(
    index: i,
    name: name,
    isUser: user,
    sendDate: date,
    mes: rawBody,
    swipeId: 0,
    swipes: [rawBody],
    raw: {
      'name': name,
      'is_user': user,
      'send_date': date,
      'mes': rawBody,
      'swipe_id': 0,
      'swipes': [rawBody],
    },
  );
}

List<ChatMessage> _many(int count) => [for (var i = 0; i < count; i++) _msg(i)];

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  String reason = 'condition',
  Duration step = const Duration(milliseconds: 20),
  int maxPumps = 300,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    await tester.pump(step);
    if (condition()) return;
  }
  fail('等待超时：$reason');
}

const _budget = ReaderCacheBudget(
  imageMaxBytes: 1 << 20,
  imageMaxEntries: 4,
  renderCacheCapacity: 20,
);

Widget _readerApp({
  required StRepository repo,
  required SyncCoordinator coordinator,
}) => ProviderScope(
  overrides: [
    repositoryProvider.overrideWithValue(repo),
    syncCoordinatorProvider.overrideWithValue(coordinator),
    readerCacheBudgetProvider.overrideWithValue(_budget),
  ],
  child: const MaterialApp(
    home: ReaderPage(avatar: 'alice.png', chat: 'chat1'),
  ),
);

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  testWidgets('冷启动从持久渲染缓存恢复：新会话首屏正文零渲染未命中且不等待网络', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tempDir = Directory.systemTemp.createTempSync('stgo-render-persist-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
      await db.saveSnapshot(
        'http://127.0.0.1:1',
        'alice',
        'alice.png',
        'chat1',
        _many(4),
      );
    });

    // 在线快照始终挂起：展示只能来自本地缓存，且不应因等待网络而空白。
    final pending = Completer<List<ChatMessage>>();
    final client1 = _FakeClient()..onChat = (_, _) => pending.future;
    final repo1 = StRepository(client: client1, db: db, account: 'alice');
    final coordinator1 = SyncCoordinator(
      repo: repo1,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    late dynamic firstState;
    try {
      await tester.pumpWidget(
        _readerApp(repo: repo1, coordinator: coordinator1),
      );
      firstState = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            firstState.debugLoadedFloorCount == 4 &&
            find
                .textContaining('floor 0 的正文', findRichText: true)
                .evaluate()
                .isNotEmpty,
        reason: '首次会话展示缓存正文',
      );
      expect(firstState.debugRenderCacheMisses, greaterThan(0));

      // 等渲染后的防抖持久化定时器触发，并留出真实异步数据库事务时间。
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    } finally {
      coordinator1.dispose();
      client1.close();
    }

    // 全新的仓库、协调器与阅读页，模拟进程重启后的冷启动，不共享任何内存缓存。
    final pending2 = Completer<List<ChatMessage>>();
    final client2 = _FakeClient()..onChat = (_, _) => pending2.future;
    final repo2 = StRepository(client: client2, db: db, account: 'alice');
    final coordinator2 = SyncCoordinator(
      repo: repo2,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(
        _readerApp(repo: repo2, coordinator: coordinator2),
      );
      final secondState = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            secondState.debugLoadedFloorCount == 4 &&
            find
                .textContaining('floor 3 的正文', findRichText: true)
                .evaluate()
                .isNotEmpty,
        reason: '重启后从持久缓存展示正文',
      );
      // 留出几帧，防止 hydration 尚未完成时先渲染再命中被误判通过。
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(
        secondState.debugRenderCacheMisses,
        0,
        reason: '持久缓存恢复后首个窗口应全部命中，不能重新解析正文',
      );
      final hitsBeforeRepaint = secondState.debugRenderCacheHits as int;
      expect(
        hitsBeforeRepaint,
        greaterThan(0),
        reason: '还原后的正文必须走真实命中路径，不能只查长度或 misses',
      );
      tester.element(find.byType(ReaderPage)).markNeedsBuild();
      await tester.pump(const Duration(milliseconds: 20));
      expect(
        secondState.debugRenderCacheHits as int,
        greaterThan(hitsBeforeRepaint),
        reason: '再次重建仍应命中同一条目并刷新 LRU 访问顺序',
      );
      expect(
        find.textContaining('floor 0 的正文', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('floor 3 的正文', findRichText: true),
        findsOneWidget,
      );
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator2.dispose();
      client2.close();
      await tester.runAsync(() async {
        await db.close();
        tempDir.deleteSync(recursive: true);
      });
    }
  });
}
