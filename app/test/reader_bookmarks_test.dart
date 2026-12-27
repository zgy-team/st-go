import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/bookmarks.dart';
import 'package:st_go/core/reading_progress.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/core/sync_coordinator.dart';
import 'package:st_go/features/reader/reader_page.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

class _FakeClient extends SillyTavernClient {
  _FakeClient() : super(baseUrl: 'http://127.0.0.1:1');

  final Map<String, List<ChatMessage>> chats = {};
  int enqueueCalls = 0;
  int chatGetCalls = 0;
  String chatVersion = 'v1';
  Completer<void>? chatGetGate;
  bool chatGetWaiting = false;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async =>
      RemoteObserve(
        epoch: 'ep-1',
        serverVersion: '0.1.22',
        online: true,
        workerPresence: 'fresh',
        ready: true,
        tagProtocol: 2,
        tagStatus: 'ready',
        chatVersion: chatVersion,
      );

  @override
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) async {
    chatGetCalls++;
    final gate = chatGetGate;
    if (gate != null) {
      chatGetGate = null;
      chatGetWaiting = true;
      await gate.future;
      chatGetWaiting = false;
    }
    return chats[chat] ?? const [];
  }

  @override
  Future<RemoteJob> remoteEnqueue({
    required RemoteTarget target,
    required String epoch,
    required String requestId,
    required String action,
    String? text,
    FloorRef? ref,
    RemoteTarget? destination,
  }) async {
    enqueueCalls++;
    throw StateError('本地书签不应向服务器写入');
  }
}

class _DelayedBookmarkRepo extends StRepository {
  _DelayedBookmarkRepo({
    required super.client,
    required super.db,
    required super.account,
  });

  int delayNext = 0;
  bool delayEntered = false;
  final Completer<void> _gate = Completer<void>();

  void releaseDelayed() {
    if (!_gate.isCompleted) _gate.complete();
  }

  @override
  Future<List<FloorBookmark>> listBookmarks({
    String? avatar,
    int limit = 100,
  }) async {
    final rows = await super.listBookmarks(avatar: avatar, limit: limit);
    if (delayNext > 0) {
      delayNext--;
      delayEntered = true;
      await _gate.future;
    }
    return rows;
  }
}

List<ChatMessage> _messages(
  String prefix, {
  int count = 10,
  String datePrefix = '2026-12-25 10:00',
}) => [
  for (var i = 0; i < count; i++)
    () {
      final body = '<content>$prefix 第 $i 楼正文</content>';
      final date = '$datePrefix:${i.toString().padLeft(2, '0')}';
      return ChatMessage(
        index: i,
        name: i.isEven ? 'Alice' : 'You',
        isUser: i.isOdd,
        sendDate: date,
        mes: body,
        swipeId: 0,
        swipes: [body],
        raw: {
          'name': i.isEven ? 'Alice' : 'You',
          'is_user': i.isOdd,
          'send_date': date,
          'mes': body,
          'swipe_id': 0,
          'swipes': [body],
        },
      );
    }(),
];

String _version(ChatMessage m) =>
    contentVersion(mes: m.mes, name: m.name, type: m.extraType);

FloorBookmark _bookmarkFor(
  ChatMessage m, {
  String chat = 'chat1',
  int floor = 2,
  String label = '',
  int viewedSwipe = 0,
  String avatar = 'alice.png',
}) => FloorBookmark(
  baseUrl: 'http://127.0.0.1:1',
  account: 'alice',
  avatar: avatar,
  chat: chat,
  floorIndex: floor,
  sendDate: m.sendDate,
  isUser: m.isUser,
  swipeId: m.swipeId,
  contentVersion: _version(m),
  viewedSwipe: viewedSwipe,
  viewedContentVersion: _version(m),
  label: label,
  createdAt: 1,
  updatedAt: 1,
);

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  String reason = 'condition',
  Duration step = const Duration(milliseconds: 20),
  int maxPumps = 250,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    await tester.pump(step);
    if (condition()) return;
  }
  fail('等待超时：$reason');
}

Widget _app(
  StRepository repo,
  SyncCoordinator coordinator, {
  required String chat,
  Key? key,
  int? focusBookmarkId,
  GlobalKey<NavigatorState>? navigatorKey,
  bool observeRoutes = false,
}) => ProviderScope(
  overrides: [
    repositoryProvider.overrideWithValue(repo),
    syncCoordinatorProvider.overrideWithValue(coordinator),
  ],
  child: MaterialApp(
    navigatorKey: navigatorKey,
    navigatorObservers: observeRoutes
        ? [readerRouteObserver]
        : const <NavigatorObserver>[],
    home: ReaderPage(
      key: key,
      avatar: 'alice.png',
      chat: chat,
      focusBookmarkId: focusBookmarkId,
    ),
  ),
);

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  testWidgets('长按楼层加入本地书签（可选名称）、查看列表并移除；全程零远端写入', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;
    final tempDir = Directory.systemTemp.createTempSync('stgo-bookmark-ui-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    client.chats['chat1'] = _messages('原聊天');
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    try {
      await tester.pumpWidget(_app(repo, coordinator, chat: 'chat1'));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('原聊天 第 2 楼正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏正文',
      );

      await tester.longPress(
        find.textContaining('原聊天 第 2 楼正文', findRichText: true).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('加入书签'), findsOneWidget);
      await tester.tap(find.text('加入书签'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('bookmark-name-input')), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('bookmark-name-input')),
        '雨夜书签',
      );
      await tester.tap(find.byKey(const ValueKey('bookmark-save')));
      await _pumpUntil(
        tester,
        () => find.text('已加入书签').evaluate().isNotEmpty,
        reason: '保存书签提示',
      );
      var saved = await tester.runAsync(
        () => repo.listBookmarks(avatar: 'alice.png'),
      );
      expect(saved, hasLength(1));
      expect(saved!.single.label, '雨夜书签');
      expect(saved.single.floorIndex, 2);
      expect(saved.single.sendDate, '2026-12-25 10:00:02');
      expect(client.enqueueCalls, 0);

      await tester.tap(find.byTooltip('书签'));
      await tester.pumpAndSettle();
      expect(find.text('雨夜书签'), findsOneWidget);
      expect(
        find.byKey(ValueKey('bookmark-row-${saved.single.id}')),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('移除书签'));
      await _pumpUntil(
        tester,
        () => find.text('已移除书签').evaluate().isNotEmpty,
        reason: '移除书签提示',
      );
      saved = await tester.runAsync(
        () => repo.listBookmarks(avatar: 'alice.png'),
      );
      expect(saved, isEmpty);
      expect(client.enqueueCalls, 0);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('跨聊天书签从列表进入对应聊天并定位原楼；原楼丢失仅提示不跳别楼', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;
    final tempDir = Directory.systemTemp.createTempSync('stgo-bookmark-cross-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    client.chats['chat1'] = _messages('原聊天');
    client.chats['chat2'] = _messages('另一聊天', datePrefix: '2026-12-26 09:00');
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final crossId = await tester.runAsync(
      () => repo.saveBookmark(
        _bookmarkFor(
          client.chats['chat2']![4],
          chat: 'chat2',
          floor: 4,
          label: '另一聊天书签',
        ),
      ),
    );
    final missingId = await tester.runAsync(
      () => repo.saveBookmark(
        _bookmarkFor(
          ChatMessage(
            index: 0,
            name: 'Gone',
            isUser: false,
            sendDate: '2020-01-01 00:00:00',
            mes: '已经删除的原楼',
            swipeId: 0,
          ),
          chat: 'chat1',
          floor: 4,
          label: '丢失的原楼',
        ),
      ),
    );
    try {
      await tester.pumpWidget(_app(repo, coordinator, chat: 'chat1'));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('原聊天 第 0 楼正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: 'chat1 首屏',
      );
      await tester.tap(find.byTooltip('书签'));
      await tester.pumpAndSettle();
      expect(find.text('另一聊天书签'), findsOneWidget);
      expect(find.text('来自聊天 chat2'), findsNothing);
      expect(find.textContaining('来自聊天 chat2'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('bookmark-row-$crossId')));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('另一聊天 第 4 楼正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '跨聊天气泡路由到 chat2',
      );
      final pushed = tester.widget<ReaderPage>(find.byType(ReaderPage).last);
      expect(pushed.chat, 'chat2');
      expect(pushed.focusBookmarkId, crossId);
      expect(client.enqueueCalls, 0);

      // 原楼已删除的书签：显式提示，不落到旧下标 4 的另一楼。
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 100));
      final priorMessage = client.chats['chat1']![1];
      final priorVersion = contentVersion(
        mes: priorMessage.mes,
        name: priorMessage.name,
        type: priorMessage.extraType,
      );
      await tester.runAsync(
        () => repo.saveReadingProgress(
          ReadingProgress(
            baseUrl: repo.baseUrl,
            account: 'alice',
            avatar: 'alice.png',
            chat: 'chat1',
            floorIndex: 1,
            sendDate: priorMessage.sendDate,
            isUser: priorMessage.isUser,
            swipeId: priorMessage.swipeId,
            contentVersion: priorVersion,
            viewedSwipe: 0,
            viewedContentVersion: priorVersion,
            stableIdentity: true,
            anchorFraction: 0.1,
            totalFloors: 10,
            fetchedAt: 1,
            savedAt: 1,
          ),
        ),
      );
      await tester.pumpWidget(
        _app(
          repo,
          coordinator,
          chat: 'chat1',
          key: const ValueKey('missing-bookmark'),
          focusBookmarkId: missingId,
        ),
      );
      await _pumpUntil(
        tester,
        () => find.textContaining('原楼已不在当前聊天中，书签未跳转').evaluate().isNotEmpty,
        reason: '丢失书签提示',
      );
      expect(
        find.textContaining('原聊天 第 0 楼正文', findRichText: true),
        findsWidgets,
      );
      final afterMissing = await tester.runAsync(
        () => repo.loadReadingProgress('alice.png', 'chat1'),
      );
      expect(afterMissing?.floorIndex, 1, reason: '缺失书签不能猜测跳楼或写回阅读进度');
      expect(afterMissing?.sendDate, priorMessage.sendDate);
      expect(afterMissing?.floorIndex, isNot(4));
      expect(client.enqueueCalls, 0);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('别的角色的书签即使 id 可见也不能在当前角色阅读器定位或写进度', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;
    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-bookmark-avatar-',
    );
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    client.chats['chat1'] = _messages('原聊天');
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final wrongAvatarId = await tester.runAsync(
      () => repo.saveBookmark(
        _bookmarkFor(
          client.chats['chat1']![4],
          chat: 'chat1',
          floor: 4,
          label: '别的角色书签',
          avatar: 'bob.png',
        ),
      ),
    );
    try {
      await tester.pumpWidget(
        _app(
          repo,
          coordinator,
          chat: 'chat1',
          key: const ValueKey('wrong-avatar-bookmark'),
          focusBookmarkId: wrongAvatarId,
        ),
      );
      await _pumpUntil(
        tester,
        () => find.textContaining('书签不存在或不属于当前账号').evaluate().isNotEmpty,
        reason: '跨角色书签拒绝提示',
      );
      final progress = await tester.runAsync(
        () => repo.loadReadingProgress('alice.png', 'chat1'),
      );
      expect(progress, isNull, reason: '别的角色的书签不能写当前角色阅读进度');
      expect(client.enqueueCalls, 0);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('失效书签无缓存打开时回退本账号旧续读位置并保留提示', (tester) async {
    await _expectMissingBookmarkFallback(tester, cached: false);
  });

  testWidgets('失效书签命中本地缓存时仍回退本账号旧续读位置并保留提示', (tester) async {
    await _expectMissingBookmarkFallback(tester, cached: true);
  });

  testWidgets('有效书签优先于旧续读记录，不因加载回退数据而错跳旧位置', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;
    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-bookmark-priority-',
    );
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    final messages = _messages('原聊天', count: 80);
    client.chats['chat1'] = messages;
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final bookmarkId = await tester.runAsync(
      () => repo.saveBookmark(
        _bookmarkFor(messages[65], chat: 'chat1', floor: 65, label: '有效书签'),
      ),
    );
    final prior = messages[15];
    final priorVersion = _version(prior);
    await tester.runAsync(
      () => repo.saveReadingProgress(
        ReadingProgress(
          baseUrl: repo.baseUrl,
          account: 'alice',
          avatar: 'alice.png',
          chat: 'chat1',
          floorIndex: 15,
          sendDate: prior.sendDate,
          isUser: prior.isUser,
          swipeId: prior.swipeId,
          contentVersion: priorVersion,
          viewedSwipe: 0,
          viewedContentVersion: priorVersion,
          stableIdentity: true,
          anchorFraction: 0.1,
          totalFloors: messages.length,
          fetchedAt: 1,
          savedAt: 1,
        ),
      ),
    );
    try {
      await tester.pumpWidget(
        _app(
          repo,
          coordinator,
          chat: 'chat1',
          key: const ValueKey('valid-bookmark-priority'),
          focusBookmarkId: bookmarkId,
        ),
      );
      await _pumpUntil(
        tester,
        () => _isOnScreen(
          tester,
          find.textContaining('原聊天 第 65 楼正文', findRichText: true),
        ),
        reason: '有效书签定位到第 65 楼',
      );
      // 以正常帧步进完成 300ms 滚动动画，再等过 600ms 停顿落盘；单次
      // pump(800ms) 会先触发计时器、后绘画动画帧，制造测试专有的假位置。
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      final progress = await tester.runAsync(
        () => repo.loadReadingProgress('alice.png', 'chat1'),
      );
      // 顶层可能露出目标楼上方半截相邻楼；只要已从旧位置 15 迁到书签
      // 目标附近并真实落盘即可，不能要求像素对齐恰好记为目标楼。
      expect(progress?.floorIndex, inInclusiveRange(63, 65));
      expect(client.enqueueCalls, 0);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('原楼时间戳不唯一时拒绝加入书签，不猜测引用其他楼层', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;
    final tempDir = Directory.systemTemp.createTempSync('stgo-bookmark-dup-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    final messages = _messages('原聊天');
    final duplicate = messages[2];
    const duplicateBody = '<content>原聊天 时间戳重复楼正文</content>';
    messages[3] = ChatMessage(
      index: 3,
      name: duplicate.name,
      isUser: duplicate.isUser,
      sendDate: duplicate.sendDate,
      mes: duplicateBody,
      swipeId: 0,
      swipes: const [duplicateBody],
      raw: {
        'name': duplicate.name,
        'is_user': duplicate.isUser,
        'send_date': duplicate.sendDate,
        'mes': duplicateBody,
        'swipe_id': 0,
        'swipes': const [duplicateBody],
      },
    );
    client.chats['chat1'] = messages;
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    try {
      await tester.pumpWidget(_app(repo, coordinator, chat: 'chat1'));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('时间戳重复楼正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '重复时间戳楼首屏',
      );
      await tester.longPress(
        find.textContaining('时间戳重复楼正文', findRichText: true).first,
      );
      await _pumpUntil(
        tester,
        () => find.textContaining('这一楼不能操作').evaluate().isNotEmpty,
        reason: '拒绝歧义楼操作提示',
      );
      expect(find.text('加入书签'), findsNothing);
      final saved = await tester.runAsync(
        () => repo.listBookmarks(avatar: 'alice.png'),
      );
      expect(saved, isEmpty);
      expect(client.enqueueCalls, 0);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('跨聊天书签页返回后重新读取列表，已删除书签不残留', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;
    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-bookmark-return-refresh-',
    );
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    client.chats['chat1'] = _messages('原聊天');
    client.chats['chat2'] = _messages('另一聊天', datePrefix: '2026-12-26 09:00');
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final crossId = await tester.runAsync(
      () => repo.saveBookmark(
        _bookmarkFor(
          client.chats['chat2']![4],
          chat: 'chat2',
          floor: 4,
          label: '往返待删书签',
        ),
      ),
    );
    try {
      await tester.pumpWidget(_app(repo, coordinator, chat: 'chat1'));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('原聊天 第 0 楼正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: 'chat1 首屏',
      );
      await tester.tap(find.byTooltip('书签'));
      await tester.pumpAndSettle();
      expect(find.text('往返待删书签'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('bookmark-row-$crossId')));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('另一聊天 第 4 楼正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '跨聊天书签进入 chat2',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('书签'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byKey(ValueKey('bookmark-row-$crossId')),
          matching: find.byTooltip('移除书签'),
        ),
      );
      await _pumpUntil(
        tester,
        () => find.text('已移除书签').evaluate().isNotEmpty,
        reason: '被推入的阅读器移除书签',
      );
      final removed = await tester.runAsync(() => repo.loadBookmark(crossId!));
      expect(removed, isNull);

      await tester.pageBack();
      await _pumpUntil(
        tester,
        () => find
            .textContaining('原聊天 第 0 楼正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '返回 chat1 阅读器',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('书签'));
      await _pumpUntil(
        tester,
        () => find.textContaining('还没有书签').evaluate().isNotEmpty,
        reason: '返回后打开书签列表应读取到已删除状态',
      );
      expect(find.text('往返待删书签'), findsNothing);
      expect(client.enqueueCalls, 0);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('同聊天打开书签恢复书签候选 swipe，不被旧只读候选覆盖', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;
    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-bookmark-swipe-reset-',
    );
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    final messages = [
      for (var i = 0; i < 4; i++)
        ChatMessage(
          index: i,
          name: 'Alice',
          isUser: false,
          sendDate: '2026-12-25 10:00:0$i',
          mes: '<content>候选楼$i-v1</content>',
          swipeId: 0,
          swipes: [
            '<content>候选楼$i-v1</content>',
            '<content>候选楼$i-v2</content>',
            '<content>候选楼$i-v3</content>',
          ],
          raw: {
            'name': 'Alice',
            'is_user': false,
            'send_date': '2026-12-25 10:00:0$i',
            'mes': '<content>候选楼$i-v1</content>',
            'swipe_id': 0,
            'swipes': [
              '<content>候选楼$i-v1</content>',
              '<content>候选楼$i-v2</content>',
              '<content>候选楼$i-v3</content>',
            ],
          },
        ),
    ];
    client.chats['chat1'] = messages;
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final bookmarkId = await tester.runAsync(
      () => repo.saveBookmark(
        _bookmarkFor(
          messages[0],
          chat: 'chat1',
          floor: 0,
          label: '首选候选书签',
          viewedSwipe: 0,
        ),
      ),
    );
    final floor = find.byKey(const ValueKey('reader-floor-0'));
    Finder rendered(String text) =>
        find.textContaining(text, findRichText: true);
    try {
      await tester.pumpWidget(_app(repo, coordinator, chat: 'chat1'));
      await _pumpUntil(
        tester,
        () => rendered('候选楼0-v1').evaluate().isNotEmpty,
        reason: '候选楼首屏',
      );
      await tester.tap(
        find.descendant(of: floor, matching: find.byTooltip('下一版（只读）')),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: floor, matching: find.text('2/3')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: floor, matching: rendered('候选楼0-v2')),
        findsWidgets,
      );

      await tester.tap(find.byTooltip('书签'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('bookmark-row-$bookmarkId')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: floor, matching: find.text('1/3')),
        findsOneWidget,
        reason: '书签记录的是首要候选，不能继续显示残留的只读 2/3 覆盖',
      );
      expect(
        find.descendant(of: floor, matching: rendered('候选楼0-v1')),
        findsWidgets,
      );
      expect(rendered('候选楼0-v2'), findsNothing);

      await tester.pump(const Duration(milliseconds: 900));
      ReadingProgress? saved;
      for (var i = 0; i < 80; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        saved = await tester.runAsync<ReadingProgress?>(
          () => repo.loadReadingProgress('alice.png', 'chat1'),
        );
        if (saved?.floorIndex == 0 && saved?.viewedSwipe == 0) break;
      }
      expect(saved?.floorIndex, 0);
      expect(saved?.viewedSwipe, 0, reason: '书签定位后保存的阅读进度应为书签候选，而不是旧只读候选');
      expect(
        saved?.viewedContentVersion,
        contentVersion(
          mes: messages[0].swipes[0],
          name: messages[0].name,
          type: messages[0].extraType,
        ),
      );
      expect(client.enqueueCalls, 0);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('同聊天书签滚动定位期间前楼插入到达新快照，仍落到书签原楼并保存目标位置', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;
    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-bookmark-sync-during-scroll-',
    );
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    // 正文要超过一屏，书签跳转才有可观察的 300ms 滚动动画。
    final messages = _messages('同步书签', count: 60);
    client.chats['chat1'] = messages;
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final bookmarkId = await tester.runAsync(
      () => repo.saveBookmark(
        _bookmarkFor(messages[30], chat: 'chat1', floor: 30, label: '三十楼书签'),
      ),
    );
    final gate = Completer<void>();
    try {
      await tester.pumpWidget(_app(repo, coordinator, chat: 'chat1'));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('同步书签 第 0 楼正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '同步书签首屏',
      );
      await _pumpUntil(
        tester,
        () => client.chatGetCalls >= 1,
        reason: '首份在线快照完成',
      );
      // 让下一轮 observe 看到 v2，但把 v2 快照的 chatGet 卡在途；打开
      // 书签面板（列表读取是本地库，不依赖该网络请求）。
      client.chatVersion = 'v2';
      client.chatGetGate = gate;
      await tester.tap(find.byTooltip('书签'));
      await _pumpUntil(
        tester,
        () =>
            client.chatGetWaiting &&
            find
                .byKey(ValueKey('bookmark-row-$bookmarkId'))
                .evaluate()
                .isNotEmpty,
        reason: '书签列表出现且 v2 快照在途',
      );
      // 面板滑入动画完成后列表行才在可点击区域；此时网络快照仍被 gate 卡住。
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.byKey(ValueKey('bookmark-row-$bookmarkId')));
      // 等滚动动画真正离开顶楼但仍未到第 30 楼，再放行快照，模拟电脑
      // 刚好在书签跳转动画中推送聊天版本变化。
      var reachedMidScroll = false;
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        final top =
            (tester.state(
                  find.byType(ReaderPage),
                ) as dynamic).debugFirstVisibleFloor
                as int?;
        if (top != null && top > 0 && top < 30) {
          reachedMidScroll = true;
          break;
        }
      }
      expect(reachedMidScroll, isTrue, reason: '书签跳转动效应先到中间楼层');
      // 电脑在动画期间往目标之前插入一楼：书签必须按稳定身份重新解析到新下标 31，
      // 不能继续用动画开始时缓存的旧下标 30。
      final before = client.chats['chat1']!;
      ChatMessage moved(ChatMessage m, int index) => ChatMessage(
        index: index,
        name: m.name,
        isUser: m.isUser,
        sendDate: m.sendDate,
        mes: m.mes,
        swipeId: m.swipeId,
        swipes: m.swipes,
        isSystem: m.isSystem,
        extraType: m.extraType,
        raw: m.raw,
      );
      const insertedDate = '2026-12-25 09:59:59';
      const insertedBody = '<content>电脑在目标前插入的新楼</content>';
      final movedMessages = <ChatMessage>[];
      for (var i = 0; i < before.length; i++) {
        if (i == 3) {
          movedMessages.add(
            ChatMessage(
              index: movedMessages.length,
              name: 'Alice',
              isUser: false,
              sendDate: insertedDate,
              mes: insertedBody,
              swipeId: 0,
              swipes: const [insertedBody],
              raw: const {
                'name': 'Alice',
                'is_user': false,
                'send_date': insertedDate,
                'mes': insertedBody,
                'swipe_id': 0,
                'swipes': [insertedBody],
              },
            ),
          );
        }
        movedMessages.add(moved(before[i], movedMessages.length));
      }
      client.chats['chat1'] = movedMessages;
      if (!gate.isCompleted) gate.complete();
      // 给在途 chatGet → 本地快照事务 → SyncSnapshotEvent 足够帧完成。
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpAndSettle();
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      final finalTop = state.debugFirstVisibleFloor as int?;
      expect(
        finalTop != null && finalTop >= 28 && finalTop <= 31,
        isTrue,
        reason: '书签滚动中收到的快照不得把读者拽回动画中间楼层',
      );
      expect(
        find.byKey(const ValueKey('reader-floor-31')),
        findsOneWidget,
        reason: '前楼插入后书签原楼应移动到下标 31 并仍在当前视口附近',
      );
      final targetTop = tester
          .getTopLeft(find.byKey(const ValueKey('reader-floor-31')))
          .dy;
      expect(
        targetTop >= 0 && targetTop <= 220,
        isTrue,
        reason: '书签原楼应停在视口前部（alignment 0.1），实际顶部偏移 $targetTop',
      );
      var saved = await tester.runAsync<ReadingProgress?>(
        () => repo.loadReadingProgress('alice.png', 'chat1'),
      );
      for (var i = 0; i < 80 && saved?.floorIndex != finalTop; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        saved = await tester.runAsync<ReadingProgress?>(
          () => repo.loadReadingProgress('alice.png', 'chat1'),
        );
      }
      expect(
        saved?.floorIndex,
        finalTop,
        reason: '书签跳转后的续读位置应记录稳定后的视口前楼，而不是被快照打断的中间楼层',
      );
      expect(client.enqueueCalls, 0);
    } finally {
      if (!gate.isCompleted) gate.complete();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('较早发起的书签列表读取迟到返回时，不覆盖较新的列表和楼层菜单', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;
    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-bookmark-stale-list-',
    );
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    final messages = _messages('原聊天');
    client.chats['chat1'] = messages;
    final repo = _DelayedBookmarkRepo(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final bookmarkId = await tester.runAsync(
      () => repo.saveBookmark(
        _bookmarkFor(messages[2], chat: 'chat1', floor: 2, label: '将被删除'),
      ),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    try {
      await tester.pumpWidget(
        _app(
          repo,
          coordinator,
          chat: 'chat1',
          navigatorKey: navigatorKey,
          observeRoutes: true,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('原聊天 第 2 楼正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: 'chat1 首屏',
      );

      // 旧查询先取走含书签的结果但尚未返回；期间书签被另一条路由删除，
      // 用户打开书签页触发的新查询应得到空列表。
      repo.delayNext = 1;
      unawaited(
        navigatorKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('临时覆盖页')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      navigatorKey.currentState!.pop();
      await _pumpUntil(
        tester,
        () => repo.delayEntered,
        reason: '返回阅读器后的旧书签查询开始',
      );
      await tester.runAsync(() => repo.deleteBookmark(bookmarkId!));
      expect(
        await tester.runAsync(() => repo.loadBookmark(bookmarkId!)),
        isNull,
      );

      await tester.tap(find.byTooltip('书签'));
      await _pumpUntil(
        tester,
        () => find.textContaining('还没有书签').evaluate().isNotEmpty,
        reason: '新查询读取到已删除状态',
      );
      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();

      // 放行较早的旧结果：它携带已不存在的书签，不能回写覆盖新列表。
      repo.releaseDelayed();
      await tester.pumpAndSettle();
      await tester.longPress(
        find.textContaining('原聊天 第 2 楼正文', findRichText: true).first,
      );
      await tester.pumpAndSettle();
      expect(
        find.text('加入书签'),
        findsOneWidget,
        reason: '本地库已无书签，菜单不能仍显示“移除书签”',
      );
      expect(find.text('移除书签'), findsNothing);
      expect(client.enqueueCalls, 0);
    } finally {
      repo.releaseDelayed();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('书签读取挂起期间前楼插入，长按旧楼不得对移位后的楼层展示或执行操作', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;
    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-floor-action-stale-index-',
    );
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    final initial = _messages('移位保护');
    client.chats['chat1'] = initial;
    final repo = _DelayedBookmarkRepo(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    try {
      // 初始书签读取被挂起；首屏聊天已可用，长按操作必须等它完成。
      repo.delayNext = 1;
      await tester.pumpWidget(_app(repo, coordinator, chat: 'chat1'));
      await _pumpUntil(
        tester,
        () =>
            repo.delayEntered &&
            find
                .textContaining('移位保护 第 2 楼正文', findRichText: true)
                .evaluate()
                .isNotEmpty,
        reason: '首屏聊天就绪且书签读取挂起',
      );
      await tester.longPress(
        find.textContaining('移位保护 第 2 楼正文', findRichText: true).first,
      );
      await tester.pump();
      expect(repo.delayEntered, isTrue);

      // 电脑端在前楼插入一楼并推送新快照：旧目标从下标 2 移到下标 3。
      const insertedDate = '2026-12-25 09:59:59';
      const insertedBody = '<content>移位保护 新插入的楼</content>';
      final moved = <ChatMessage>[
        ChatMessage(
          index: 0,
          name: 'Alice',
          isUser: false,
          sendDate: insertedDate,
          mes: insertedBody,
          swipeId: 0,
          swipes: const [insertedBody],
          raw: const {
            'name': 'Alice',
            'is_user': false,
            'send_date': insertedDate,
            'mes': insertedBody,
            'swipe_id': 0,
            'swipes': [insertedBody],
          },
        ),
        for (var i = 0; i < initial.length; i++)
          ChatMessage(
            index: i + 1,
            name: initial[i].name,
            isUser: initial[i].isUser,
            sendDate: initial[i].sendDate,
            mes: initial[i].mes,
            swipeId: initial[i].swipeId,
            swipes: initial[i].swipes,
            isSystem: initial[i].isSystem,
            extraType: initial[i].extraType,
            raw: initial[i].raw,
          ),
      ];
      client.chatVersion = 'v2';
      client.chats['chat1'] = moved;
      await _pumpUntil(
        tester,
        () => find
            .textContaining('移位保护 新插入的楼', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '含前楼插入的新快照落地',
      );

      // 旧书签读取迟到返回，不能继续用已经从 2 变成 1 的下标操作相邻楼。
      repo.releaseDelayed();
      await _pumpUntil(
        tester,
        () =>
            find.text('这一楼已经变了，请重新选择').evaluate().isNotEmpty ||
            find.text('第 3 楼 · You').evaluate().isNotEmpty,
        reason: '旧长按要么被安全拒绝，要么旧码误开移位楼菜单',
      );
      expect(find.text('这一楼已经变了，请重新选择'), findsOneWidget);
      expect(find.text('第 3 楼 · You'), findsNothing);
      expect(find.text('加入书签'), findsNothing);
      final saved = await tester.runAsync(
        () => repo.listBookmarks(avatar: 'alice.png'),
      );
      expect(saved, isEmpty, reason: '原楼已移动，不得对移位后的相邻楼提供操作');
      expect(client.enqueueCalls, 0);
    } finally {
      repo.releaseDelayed();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    }
  });
}

Future<void> _expectMissingBookmarkFallback(
  WidgetTester tester, {
  required bool cached,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  databaseFactory = databaseFactoryFfiNoIsolate;
  final tempDir = Directory.systemTemp.createTempSync(
    'stgo-bookmark-fallback-',
  );
  late AppDb db;
  await tester.runAsync(() async {
    db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
  });
  final client = _FakeClient();
  final messages = _messages('原聊天', count: 40);
  client.chats['chat1'] = messages;
  final repo = StRepository(client: client, db: db, account: 'alice');
  final coordinator = SyncCoordinator(
    repo: repo,
    idleInterval: const Duration(milliseconds: 25),
    backgroundInterval: const Duration(milliseconds: 20),
    queuePollInterval: const Duration(milliseconds: 15),
    repliedPollInterval: const Duration(milliseconds: 15),
  );
  final missingId = await tester.runAsync(
    () => repo.saveBookmark(
      _bookmarkFor(
        ChatMessage(
          index: 0,
          name: 'Gone',
          isUser: false,
          sendDate: '2020-01-01 00:00:00',
          mes: '已经删除的原楼',
          swipeId: 0,
        ),
        chat: 'chat1',
        floor: 30,
        label: '丢失的原楼',
      ),
    ),
  );
  final priorMessage = messages[25];
  final priorVersion = _version(priorMessage);
  await tester.runAsync(() async {
    await repo.saveReadingProgress(
      ReadingProgress(
        baseUrl: repo.baseUrl,
        account: 'alice',
        avatar: 'alice.png',
        chat: 'chat1',
        floorIndex: 25,
        sendDate: priorMessage.sendDate,
        isUser: priorMessage.isUser,
        swipeId: priorMessage.swipeId,
        contentVersion: priorVersion,
        viewedSwipe: 0,
        viewedContentVersion: priorVersion,
        stableIdentity: true,
        anchorFraction: 0.1,
        totalFloors: messages.length,
        fetchedAt: 1,
        savedAt: 1,
      ),
    );
    if (cached) {
      await db.saveSnapshot(
        repo.baseUrl,
        'alice',
        'alice.png',
        'chat1',
        messages,
      );
    }
  });
  try {
    await tester.pumpWidget(
      _app(
        repo,
        coordinator,
        chat: 'chat1',
        key: ValueKey('missing-bookmark-fallback-$cached'),
        focusBookmarkId: missingId,
      ),
    );
    await _pumpUntil(
      tester,
      () => find.textContaining('原楼已不在当前聊天中，书签未跳转').evaluate().isNotEmpty,
      reason: '丢失书签提示',
    );
    await _pumpUntil(
      tester,
      () => _isOnScreen(
        tester,
        find.textContaining('原聊天 第 25 楼正文', findRichText: true),
      ),
      reason: '缺失书签回退旧续读楼层',
    );
    // 等过 600ms 防抖窗口，确认回退不会把原进度改写为临时位置。
    await tester.pump(const Duration(milliseconds: 800));
    final afterMissing = await tester.runAsync(
      () => repo.loadReadingProgress('alice.png', 'chat1'),
    );
    expect(afterMissing?.floorIndex, 25);
    expect(afterMissing?.sendDate, priorMessage.sendDate);
    expect(client.enqueueCalls, 0);
  } finally {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 50));
    coordinator.dispose();
    client.close();
    await tester.runAsync(() => db.close());
    tempDir.deleteSync(recursive: true);
  }
}

bool _isOnScreen(WidgetTester tester, Finder finder) {
  if (finder.evaluate().isEmpty) return false;
  final rect = tester.getRect(finder.first);
  return rect.bottom > 0 && rect.top < 844;
}
