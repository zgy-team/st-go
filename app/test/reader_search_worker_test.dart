import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/core/sync_coordinator.dart';
import 'package:st_go/features/reader/reader_page.dart';
import 'package:st_go/features/reader/search.dart';
import 'package:st_go/features/reader/search_worker.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

class _SearchClient extends SillyTavernClient {
  _SearchClient(this.messages) : super(baseUrl: 'http://127.0.0.1:1');

  final List<ChatMessage> messages;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async =>
      RemoteObserve(
        epoch: 'ep-1',
        serverVersion: '0.1.22',
        recoveryProtocol: 2,
        tagProtocol: 2,
        online: true,
        workerPresence: 'fresh',
        ready: true,
        chatVersion: 'v1',
      );

  @override
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) async => messages;

  @override
  Future<Map<String, Object?>> settingsGet() async => const {};
}

class _PendingSearchExecutor implements ReaderSearchExecutor {
  final List<ReaderSearchRequest> requests = <ReaderSearchRequest>[];
  final List<Completer<List<MessageMatch>>> completions =
      <Completer<List<MessageMatch>>>[];
  final List<void Function(List<MessageMatch> batch)?> batchCallbacks =
      <void Function(List<MessageMatch> batch)?>[];
  int cancels = 0;
  bool disposed = false;

  @override
  bool get isSynchronous => false;

  @override
  List<MessageMatch>? searchSync(ReaderSearchRequest request) => null;

  @override
  Future<List<MessageMatch>> search(
    ReaderSearchRequest request, {
    void Function(List<MessageMatch> batch)? onBatch,
  }) {
    requests.add(request);
    batchCallbacks.add(onBatch);
    final completer = Completer<List<MessageMatch>>();
    completions.add(completer);
    return completer.future;
  }

  void emitBatch(int requestIndex, List<MessageMatch> batch) {
    batchCallbacks[requestIndex]?.call(batch);
  }

  @override
  void cancel() {
    cancels++;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    for (final completer in completions) {
      if (!completer.isCompleted) {
        completer.completeError(const ReaderSearchCancelled());
      }
    }
  }
}

ChatMessage _floor(int index, String text) {
  final content = '<content>$text</content>';
  return ChatMessage(
    index: index,
    name: 'Alice',
    isUser: false,
    sendDate: '2026-12-31 05:00:0$index',
    mes: content,
    swipeId: 0,
    swipes: [content],
    raw: {
      'name': 'Alice',
      'is_user': false,
      'send_date': '2026-12-31 05:00:0$index',
      'mes': content,
      'swipe_id': 0,
      'swipes': [content],
    },
  );
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  required String reason,
  int maxPumps = 280,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (condition()) return;
  }
  fail('等待超时：$reason');
}

void main() {
  setUpAll(sqfliteFfiInit);

  Future<
    ({
      Directory dir,
      AppDb db,
      _SearchClient client,
      SyncCoordinator coordinator,
    })
  >
  openHarness(WidgetTester tester, List<ChatMessage> messages) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;
    final dir = Directory.systemTemp.createTempSync('stgo-search-worker-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(dir.path, 'state.db'));
    });
    final client = _SearchClient(messages);
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    return (dir: dir, db: db, client: client, coordinator: coordinator);
  }

  Future<void> closeHarness(
    WidgetTester tester,
    ({
      Directory dir,
      AppDb db,
      _SearchClient client,
      SyncCoordinator coordinator,
    })
    h,
  ) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    h.coordinator.dispose();
    h.client.close();
    await tester.runAsync(() => h.db.close());
    h.dir.deleteSync(recursive: true);
  }

  testWidgets('真实 ReaderPage：异步搜索先显示加载，结果返回后展示摘要', (tester) async {
    final h = await openHarness(tester, [_floor(0, '苹果派'), _floor(1, '香蕉奶昔')]);
    final executor = _PendingSearchExecutor();
    final loading = find.byKey(const ValueKey('reader-search-loading'));
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            repositoryProvider.overrideWithValue(
              StRepository(client: h.client, db: h.db, account: 'alice'),
            ),
            syncCoordinatorProvider.overrideWithValue(h.coordinator),
          ],
          child: MaterialApp(
            home: ReaderPage(
              avatar: 'alice.png',
              chat: 'chat1',
              searchExecutor: executor,
            ),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('苹果派', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏正文加载',
      );
      await tester.tap(find.byTooltip('搜索消息'));
      await tester.pumpAndSettle();
      final searchField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '搜索消息…',
      );
      expect(searchField, findsOneWidget);
      await tester.enterText(searchField, '苹果');
      await tester.pump(const Duration(milliseconds: 200));
      expect(executor.requests.length, 1);
      expect(executor.requests.single.query, '苹果');
      expect(loading, findsOneWidget);
      expect(find.textContaining('苹果派', findRichText: true), findsNothing);

      executor.completions.first.complete(
        searchReaderMessages(executor.requests.first),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('苹果派', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '异步结果展示',
      );
      expect(loading, findsNothing);
      expect(find.textContaining('苹果派', findRichText: true), findsOneWidget);
    } finally {
      await closeHarness(tester, h);
    }
  });

  testWidgets('真实 ReaderPage：新查询取消旧任务，迟到旧结果不能覆盖当前结果', (tester) async {
    final h = await openHarness(tester, [_floor(0, '苹果派'), _floor(1, '香蕉奶昔')]);
    final executor = _PendingSearchExecutor();
    final loading = find.byKey(const ValueKey('reader-search-loading'));
    final progress = find.byKey(
      const ValueKey('reader-search-partial-progress'),
    );
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            repositoryProvider.overrideWithValue(
              StRepository(client: h.client, db: h.db, account: 'alice'),
            ),
            syncCoordinatorProvider.overrideWithValue(h.coordinator),
          ],
          child: MaterialApp(
            home: ReaderPage(
              avatar: 'alice.png',
              chat: 'chat1',
              searchExecutor: executor,
            ),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('苹果派', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏正文加载',
      );
      await tester.tap(find.byTooltip('搜索消息'));
      await tester.pumpAndSettle();
      final searchField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '搜索消息…',
      );
      await tester.enterText(searchField, '苹果');
      await tester.pump(const Duration(milliseconds: 200));
      expect(executor.requests.length, 1);
      executor.emitBatch(0, searchReaderMessages(executor.requests.first));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('苹果派', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '旧查询先展示部分结果',
      );
      expect(progress, findsOneWidget);
      await tester.enterText(searchField, '香蕉');
      await tester.pump(const Duration(milliseconds: 200));
      expect(executor.requests.length, 2);
      expect(executor.cancels, greaterThanOrEqualTo(1));
      expect(loading, findsOneWidget);
      expect(progress, findsNothing);
      expect(find.textContaining('苹果派', findRichText: true), findsNothing);

      // 旧查询的迟到批次也不能覆盖新查询的加载态。
      executor.emitBatch(0, searchReaderMessages(executor.requests[0]));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(loading, findsOneWidget);
      expect(find.textContaining('苹果派', findRichText: true), findsNothing);

      // 旧查询迟到：generation 已失效，结果必须被丢弃。
      executor.completions[0].complete(
        searchReaderMessages(executor.requests[0]),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(loading, findsOneWidget);
      expect(find.textContaining('苹果派', findRichText: true), findsNothing);

      executor.completions[1].complete(
        searchReaderMessages(executor.requests[1]),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('香蕉奶昔', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '新查询结果展示',
      );
      expect(loading, findsNothing);
      expect(find.textContaining('苹果派', findRichText: true), findsNothing);
    } finally {
      await closeHarness(tester, h);
    }
  });

  testWidgets('真实 ReaderPage：后台分批结果渐进展示，完成前保留进度提示', (tester) async {
    final h = await openHarness(tester, [
      _floor(0, '苹果派'),
      _floor(1, '香蕉奶昔'),
      _floor(2, '苹果布丁'),
    ]);
    final executor = _PendingSearchExecutor();
    final loading = find.byKey(const ValueKey('reader-search-loading'));
    final progress = find.byKey(
      const ValueKey('reader-search-partial-progress'),
    );
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            repositoryProvider.overrideWithValue(
              StRepository(client: h.client, db: h.db, account: 'alice'),
            ),
            syncCoordinatorProvider.overrideWithValue(h.coordinator),
          ],
          child: MaterialApp(
            home: ReaderPage(
              avatar: 'alice.png',
              chat: 'chat1',
              searchExecutor: executor,
            ),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('苹果派', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏正文加载',
      );
      await tester.tap(find.byTooltip('搜索消息'));
      await tester.pumpAndSettle();
      final searchField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '搜索消息…',
      );
      await tester.enterText(searchField, '苹果');
      await tester.pump(const Duration(milliseconds: 200));
      expect(executor.requests.length, 1);
      expect(loading, findsOneWidget);
      final all = searchReaderMessages(executor.requests.first);
      expect(all.map((m) => m.index), [0, 2]);

      executor.emitBatch(0, [all.first]);
      await _pumpUntil(
        tester,
        () => find
            .textContaining('苹果派', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首批命中渐进展示',
      );
      expect(find.textContaining('苹果布丁', findRichText: true), findsNothing);
      expect(loading, findsNothing);
      expect(progress, findsOneWidget);

      executor.emitBatch(0, [all.last]);
      await _pumpUntil(
        tester,
        () => find
            .textContaining('苹果布丁', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '后续批次渐进展示',
      );
      expect(find.textContaining('苹果派', findRichText: true), findsOneWidget);
      expect(progress, findsOneWidget);

      executor.completions.first.complete(all);
      await _pumpUntil(
        tester,
        () => progress.evaluate().isEmpty,
        reason: '终态完成提示消失',
      );
      expect(loading, findsNothing);
      expect(find.textContaining('苹果派', findRichText: true), findsOneWidget);
      expect(find.textContaining('苹果布丁', findRichText: true), findsOneWidget);
    } finally {
      await closeHarness(tester, h);
    }
  });

  testWidgets('真实 ReaderPage：搜索失败显示中性错误并可手动重试', (tester) async {
    final h = await openHarness(tester, [_floor(0, '苹果派')]);
    final executor = _PendingSearchExecutor();
    final loading = find.byKey(const ValueKey('reader-search-loading'));
    final progress = find.byKey(
      const ValueKey('reader-search-partial-progress'),
    );
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            repositoryProvider.overrideWithValue(
              StRepository(client: h.client, db: h.db, account: 'alice'),
            ),
            syncCoordinatorProvider.overrideWithValue(h.coordinator),
          ],
          child: MaterialApp(
            home: ReaderPage(
              avatar: 'alice.png',
              chat: 'chat1',
              searchExecutor: executor,
            ),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('苹果派', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏正文加载',
      );
      await tester.tap(find.byTooltip('搜索消息'));
      await tester.pumpAndSettle();
      final searchField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '搜索消息…',
      );
      await tester.enterText(searchField, '苹果');
      await tester.pump(const Duration(milliseconds: 200));
      expect(executor.requests.length, 1);
      expect(loading, findsOneWidget);

      executor.emitBatch(0, searchReaderMessages(executor.requests.first));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('苹果派', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '失败前的部分结果',
      );
      expect(progress, findsOneWidget);
      executor.completions.first.completeError(StateError('boom'));
      await _pumpUntil(
        tester,
        () => find.text('搜索失败，请重试').evaluate().isNotEmpty,
        reason: '异步失败提示',
      );
      expect(find.text('搜索失败，请重试'), findsOneWidget);
      expect(find.textContaining('boom'), findsNothing);
      expect(find.textContaining('苹果派', findRichText: true), findsNothing);
      expect(progress, findsNothing);

      await tester.tap(find.byKey(const ValueKey('reader-search-retry')));
      await tester.pump();
      expect(executor.requests.length, 2);
      expect(loading, findsOneWidget);
      executor.completions[1].complete(
        searchReaderMessages(executor.requests[1]),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('苹果派', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '重试结果展示',
      );
      expect(find.text('搜索失败，请重试'), findsNothing);
    } finally {
      await closeHarness(tester, h);
    }
  });

  testWidgets('真实 ReaderPage：连续输入只在 debounce 后发一次搜索，清空立即取消', (tester) async {
    final h = await openHarness(tester, [_floor(0, '苹果派'), _floor(1, '香蕉奶昔')]);
    final executor = _PendingSearchExecutor();
    final loading = find.byKey(const ValueKey('reader-search-loading'));
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            repositoryProvider.overrideWithValue(
              StRepository(client: h.client, db: h.db, account: 'alice'),
            ),
            syncCoordinatorProvider.overrideWithValue(h.coordinator),
          ],
          child: MaterialApp(
            home: ReaderPage(
              avatar: 'alice.png',
              chat: 'chat1',
              searchExecutor: executor,
            ),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('苹果派', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏正文加载',
      );
      await tester.tap(find.byTooltip('搜索消息'));
      await tester.pumpAndSettle();
      final searchField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '搜索消息…',
      );

      // 连续输入：旧实现会在每次 onChanged 后立即启动 isolate；
      // 新实现必须等 180ms 静默期结束，只提交最终查询。
      await tester.enterText(searchField, '苹');
      await tester.pump(const Duration(milliseconds: 80));
      expect(executor.requests, isEmpty);
      await tester.enterText(searchField, '苹果');
      await tester.pump(const Duration(milliseconds: 100));
      expect(executor.requests, isEmpty);
      expect(loading, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 100));
      expect(executor.requests.length, 1);
      expect(executor.requests.single.query, '苹果');
      expect(loading, findsOneWidget);

      // 未到 debounce 就清空查询：不启动任何搜索，定时器也必须取消。
      await tester.enterText(searchField, '香蕉');
      await tester.pump(const Duration(milliseconds: 100));
      expect(executor.requests.length, 1);
      await tester.enterText(searchField, '');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(executor.requests.length, 1);
      expect(loading, findsNothing);
    } finally {
      await closeHarness(tester, h);
    }
  });
}
