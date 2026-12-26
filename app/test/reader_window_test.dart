import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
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

/// 让测试可以卡住内存完整缓存的读取，验证加载期间快照被替换时不会越界定位。
class _GatedRepository extends StRepository {
  _GatedRepository({
    required super.client,
    required super.db,
    required super.account,
  });

  Completer<void>? gate;
  int cachedChatCalls = 0;
  Completer<void>? windowGate;
  int cachedWindowCalls = 0;

  @override
  Future<({List<ChatMessage> messages, int fetchedAt})?> cachedChat(
    String avatar,
    String chat,
  ) async {
    final pending = gate;
    cachedChatCalls++;
    // 只卡住本次阅读器“补齐完整缓存”的第一次读取；协调器在收到新快照后
    // 读取旧缓存做 diff 的调用必须继续完成，才能模拟在线快照真的到达。
    if (cachedChatCalls == 1 && pending != null) await pending.future;
    return super.cachedChat(avatar, chat);
  }

  @override
  Future<MessageWindow?> cachedChatWindow(
    String avatar,
    String chat, {
    int? beforeIndex,
    int limit = 80,
  }) async {
    cachedWindowCalls++;
    final pending = windowGate;
    if (pending != null) await pending.future;
    return super.cachedChatWindow(
      avatar,
      chat,
      beforeIndex: beforeIndex,
      limit: limit,
    );
  }
}

ChatMessage _msg(int i) {
  final body = 'floor $i 的正文';
  final rawBody = '<content>$body</content>';
  final minute = (i ~/ 60).toString().padLeft(2, '0');
  final second = (i % 60).toString().padLeft(2, '0');
  final date = '2026-12-25 10:$minute:$second';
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

/// 向上拖动一小段后等待惯性滚动停下，避免残留甩动干扰锚点断言。
Future<void> _nudgeUp(WidgetTester tester, double distance) async {
  await tester.drag(find.byType(ScrollablePositionedList), Offset(0, distance));
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

const _budget = ReaderCacheBudget(
  imageMaxBytes: 1 << 20,
  imageMaxEntries: 4,
  renderCacheCapacity: 20,
);

Future<void> _seed(AppDb db, List<ChatMessage> messages) async {
  await db.saveSnapshot(
    'http://127.0.0.1:1',
    'alice',
    'alice.png',
    'chat1',
    messages,
  );
}

Widget _readerApp({
  required StRepository repo,
  required SyncCoordinator coordinator,
  int? focusFloor,
}) => ProviderScope(
  overrides: [
    repositoryProvider.overrideWithValue(repo),
    syncCoordinatorProvider.overrideWithValue(coordinator),
    readerCacheBudgetProvider.overrideWithValue(_budget),
  ],
  child: MaterialApp(
    home: ReaderPage(
      avatar: 'alice.png',
      chat: 'chat1',
      focusFloor: focusFloor,
    ),
  ),
);

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  testWidgets('缓存尾窗首屏只读最新一页，初始定位窗口首楼且不预取旧页', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-window-tail-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
      await _seed(db, _many(2000));
    });
    final client = _FakeClient();
    final pending = Completer<List<ChatMessage>>();
    client.onChat = (_, _) => pending.future;
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(_readerApp(repo: repo, coordinator: coordinator));
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 20 &&
            find
                .textContaining('floor 1980 的正文', findRichText: true)
                .evaluate()
                .isNotEmpty,
        reason: '尾窗首屏',
      );
      await tester.pump(const Duration(milliseconds: 80));
      expect(state.debugWindowStart, 1980);
      expect(state.debugTotalFloorCount, 2000);
      expect(state.debugLoadedFloorCount, 20);
      expect(state.debugFirstVisibleFloor, 1980);
      expect(client.chatCalls, 1, reason: '在线快照仍挂起，缓存窗口独立展示');
      expect(find.textContaining('floor 1979 的正文'), findsNothing);
      expect(find.textContaining('floor 0 的正文'), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('向上滚动到占位入口才加载更早一页，前插后不跳回窗口顶部', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-window-old-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
      await _seed(db, _many(120));
    });
    final client = _FakeClient();
    final pending = Completer<List<ChatMessage>>();
    client.onChat = (_, _) => pending.future;
    final windowGate = Completer<void>();
    final repo = _GatedRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(_readerApp(repo: repo, coordinator: coordinator));
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 20 &&
            state.debugFirstVisibleFloor == 100,
        reason: '尾窗首屏',
      );
      expect(
        find.textContaining('floor 100 的正文', findRichText: true),
        findsOneWidget,
      );

      repo.windowGate = windowGate;
      repo.cachedWindowCalls = 0;
      await tester.drag(
        find.byType(ScrollablePositionedList),
        const Offset(0, 220),
      );
      await tester.pump();
      await _pumpUntil(
        tester,
        () => repo.cachedWindowCalls == 1,
        reason: '发起更早页读取',
      );
      await tester.pump(const Duration(milliseconds: 120));
      final keysBeforeOlder = state.debugRequestKeyComputations as int;
      expect(state.debugLoadedFloorCount, 20);
      windowGate.complete();
      await _pumpUntil(
        tester,
        () => state.debugLoadedFloorCount == 40 && state.debugWindowStart == 80,
        reason: '向上滚动加载更早一页',
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      final keysAfterOlder = state.debugRequestKeyComputations as int;
      expect(
        keysAfterOlder - keysBeforeOlder,
        lessThanOrEqualTo(20),
        reason: '新载入的 20 楼旧页可以计算请求，但已缓存的 20 楼尾部不应重算（旧实现会重算全部 40 楼）',
      );
      final after = state.debugFirstVisibleFloor as int?;
      expect(after, isNotNull);
      expect(
        after!,
        inInclusiveRange(85, 110),
        reason: '前插旧页后仍停留在用户原先阅读的尾部附近，而不是重置到新窗口首楼 80',
      );
      expect(state.debugTotalFloorCount, 120);
      expect(
        find.textContaining('floor 100 的正文', findRichText: true),
        findsOneWidget,
      );
      expect(client.chatCalls, 1, reason: '加载旧页只读本地缓存，不触发在线拉取');
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('窗口态收到在线追加快照：全量替换保留阅读位置并按窗口偏移提示 1 条新内容', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-window-sync-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
      await _seed(db, _many(120));
    });
    final client = _FakeClient();
    final pending = Completer<List<ChatMessage>>();
    var version = 'v1';
    client.onObserve = (_) async => RemoteObserve(
      epoch: 'ep-1',
      serverVersion: '0.1.22',
      online: true,
      workerPresence: 'fresh',
      ready: true,
      jobs: const [],
      chatVersion: version,
    );
    client.onChat = (_, _) {
      if (client.chatCalls == 1) return pending.future;
      return Future.value(_many(121));
    };
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(_readerApp(repo: repo, coordinator: coordinator));
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 20 &&
            state.debugFirstVisibleFloor == 100,
        reason: '尾窗首屏',
      );

      // 在线快照到达时带了一楼追加；旧视图只常驻 100..119 这一页。
      version = 'v2';
      pending.complete(_many(121));
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 121 &&
            state.debugWindowStart == 0 &&
            find.text('有新内容 (1)').evaluate().isNotEmpty,
        reason: '在线全量替换与新内容提示',
      );
      expect(state.debugTotalFloorCount, 121);
      final anchor = state.debugFirstVisibleFloor as int?;
      expect(anchor, isNotNull);
      expect(
        anchor!,
        inInclusiveRange(95, 110),
        reason: '全量替换后仍停留在原先约 100 楼附近，不跳回历史开头',
      );
      expect(
        find.textContaining('floor 100 的正文', findRichText: true),
        findsOneWidget,
      );
      expect(find.textContaining('floor 120 的正文'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('reader-new-content')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('floor 120 的正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '点击新内容提示后定位最新追加楼层',
      );
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('窗口态继续向上滚近顶部时提前预取更早一页，不等占位入口进入视口', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-window-prefetch-',
    );
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
      await _seed(db, _many(120));
    });
    final client = _FakeClient();
    final pending = Completer<List<ChatMessage>>();
    client.onChat = (_, _) => pending.future;
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(_readerApp(repo: repo, coordinator: coordinator));
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 20 &&
            state.debugWindowStart == 100 &&
            state.debugFirstVisibleFloor == 100,
        reason: '尾窗首屏',
      );
      expect(state.debugOlderPrefetchCount, 0, reason: '初始定位不预取旧页');

      // 第一次向上滚到占位入口：先加载一页 80..99，并保持原阅读位置。
      await tester.drag(
        find.byType(ScrollablePositionedList),
        const Offset(0, 220),
      );
      await tester.pump();
      await _pumpUntil(
        tester,
        () => state.debugLoadedFloorCount == 40 && state.debugWindowStart == 80,
        reason: '首轮向上滚动加载第一页旧楼',
      );
      await tester.pump(const Duration(milliseconds: 400));
      final beforePrefetch = state.debugFirstVisibleFloor as int;
      expect(beforePrefetch, greaterThan(82), reason: '锚点仍在窗口中部附近');

      // 继续小步向上滚：当可见首楼距窗口顶部只剩两楼时，占位入口 79
      // 仍在视口之外，应已经在后台预取 60..79。
      for (var i = 0; i < 30; i++) {
        if (state.debugOlderPrefetchCount > 0) break;
        await _nudgeUp(tester, 90);
      }
      expect(state.debugOlderPrefetchCount, 1, reason: '接近顶部时触发预取');
      expect(state.debugOlderPrefetchFromStart, 80);
      final trigger = state.debugOlderPrefetchTriggerFloor as int;
      expect(trigger, inInclusiveRange(80, 82));
      expect(trigger, greaterThan(80), reason: '占位入口 79 尚未进入视口');
      await _pumpUntil(
        tester,
        () => state.debugLoadedFloorCount == 60 && state.debugWindowStart == 60,
        reason: '预取页合并且不整页连锁加载',
      );
      await tester.pump(const Duration(milliseconds: 400));
      final afterPrefetch = state.debugFirstVisibleFloor as int?;
      expect(afterPrefetch, isNotNull);
      expect(
        afterPrefetch!,
        inInclusiveRange(trigger - 2, trigger + 4),
        reason: '前插预取页后保持阅读锚点，不跳走',
      );
      expect(state.debugLoadedFloorCount, 60, reason: '一次只预取一页');
      expect(state.debugWindowStart, 60);
      expect(state.debugTotalFloorCount, 120);
      expect(client.chatCalls, 1, reason: '预取只读本地缓存，不触发在线拉取');
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('窗口态真实入口：长按楼层、搜索旧楼与导出会补全缓存且保留既有能力', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-window-ops-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
      await _seed(db, _many(120));
    });
    final client = _FakeClient();
    final pending = Completer<List<ChatMessage>>();
    client.onChat = (_, _) => pending.future;
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(_readerApp(repo: repo, coordinator: coordinator));
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 20 &&
            state.debugFirstVisibleFloor == 100,
        reason: '尾窗首屏',
      );

      // 长按窗口内最新页的楼层：应为操作补全全量缓存，仍能展示该楼操作。
      final tile = find.byKey(const ValueKey('reader-floor-100'));
      expect(tile, findsOneWidget);
      final keysBeforeFull = state.debugRequestKeyComputations as int;
      await tester.longPress(tile);
      await _pumpUntil(
        tester,
        () => find.text('第 101 楼 · Alice').evaluate().isNotEmpty,
        reason: '长按打开楼层操作',
      );
      await tester.pump(const Duration(milliseconds: 120));
      final keysAfterFull = state.debugRequestKeyComputations as int;
      expect(
        keysAfterFull - keysBeforeFull,
        lessThanOrEqualTo(20),
        reason: '补全全量缓存可以计算补入的更早楼层，但已缓存尾窗的 20 楼不应重算（旧实现会额外清空全部缓存）',
      );
      expect(state.debugWindowStart, 0);
      expect(state.debugLoadedFloorCount, 120);
      Navigator.of(tester.element(find.text('第 101 楼 · Alice'))).pop();
      await tester.pump(const Duration(milliseconds: 400));

      // 搜索窗口外的旧楼：全量缓存已就绪，按真实入口搜索并跳转。
      await tester.tap(find.byTooltip('搜索消息'));
      await tester.pump();
      final searchField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '搜索消息…',
      );
      expect(searchField, findsOneWidget);
      await tester.enterText(searchField, 'floor 50 ');
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('#51'), findsOneWidget);
      await tester.tap(find.text('#51'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('floor 50 的正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '搜索结果跳转旧楼',
      );

      // 导出入口仍打开真实导出对话框，且传入的是完整消息列表。
      await tester.tap(find.byTooltip('导出'));
      await tester.pump(const Duration(milliseconds: 100));
      await _pumpUntil(
        tester,
        () => find.text('导出聊天').evaluate().isNotEmpty,
        reason: '打开导出对话框',
      );
      await tester.tap(find.text('取消'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('导出聊天'), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('窗口态旧楼深链先补全缓存再跳到目标楼层并高亮', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-window-focus-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
      await _seed(db, _many(120));
    });
    final client = _FakeClient();
    final pending = Completer<List<ChatMessage>>();
    client.onChat = (_, _) => pending.future;
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(
        _readerApp(repo: repo, coordinator: coordinator, focusFloor: 50),
      );
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 120 &&
            state.debugWindowStart == 0 &&
            (state.debugFirstVisibleFloor as int?) != null &&
            (state.debugFirstVisibleFloor as int) >= 48 &&
            (state.debugFirstVisibleFloor as int) <= 52 &&
            find
                .textContaining('floor 50 的正文', findRichText: true)
                .evaluate()
                .isNotEmpty,
        reason: '旧楼深链跳转',
      );
      expect(find.textContaining('floor 0 的正文'), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('旧页迟到且快照已更新时拒绝混入，保留当前窗口并可重试/等待新快照', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-window-stale-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
      await _seed(db, _many(120));
    });
    final client = _FakeClient();
    final pending = Completer<List<ChatMessage>>();
    client.onChat = (_, _) => pending.future;
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(_readerApp(repo: repo, coordinator: coordinator));
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 20 &&
            state.debugWindowStart == 100 &&
            state.debugFirstVisibleFloor == 100,
        reason: '尾窗首屏',
      );

      // 模拟另一处先保存了同聊更新快照：此时旧窗口再去读更早一页，
      // 返回页的 fetchedAt 已经晚于阅读器当前快照，不能拼接进旧视图。
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 12));
        await _seed(db, _many(120));
      });
      await tester.drag(
        find.byType(ScrollablePositionedList),
        const Offset(0, 220),
      );
      await tester.pump();
      await _pumpUntil(
        tester,
        () => find.text('加载失败，点击重试').evaluate().isNotEmpty,
        reason: '快照版本不一致时显示失败入口',
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(state.debugLoadedFloorCount, 20);
      expect(state.debugWindowStart, 100);
      expect(find.textContaining('floor 0 的正文'), findsNothing);

      // 点击失败入口重试，仍然只能停在当前页，不能把旧页强行拼入。
      await tester.tap(find.byKey(const ValueKey('reader-older-loader')));
      await tester.pump();
      await _pumpUntil(
        tester,
        () =>
            find.text('加载失败，点击重试').evaluate().isNotEmpty &&
            find.text('正在加载更早楼层…').evaluate().isEmpty,
        reason: '重试失败后仍可再次重试',
      );
      expect(state.debugLoadedFloorCount, 20);
      expect(state.debugWindowStart, 100);

      // 权威路径是在线新快照：一次性替换为完整列表，保留尾部锚点并提示追加。
      pending.complete(_many(121));
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 121 &&
            state.debugWindowStart == 0 &&
            state.debugTotalFloorCount == 121 &&
            find.text('有新内容 (1)').evaluate().isNotEmpty,
        reason: '新快照恢复完整视图',
      );
      final anchor = state.debugFirstVisibleFloor as int?;
      expect(anchor, isNotNull);
      expect(anchor!, inInclusiveRange(85, 110));
      expect(find.text('加载失败，点击重试'), findsNothing);
      expect(client.chatCalls, 1);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('输入栏按楼层号跳转：窗口旧楼先补全缓存并定位高亮，保留草稿且不写服务器', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-jump-floor-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
      await _seed(db, _many(120));
    });
    final client = _FakeClient();
    final pending = Completer<List<ChatMessage>>();
    client.onChat = (_, _) => pending.future;
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(_readerApp(repo: repo, coordinator: coordinator));
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 20 &&
            state.debugFirstVisibleFloor == 100,
        reason: '尾窗首屏',
      );

      final composer = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.hintText == '输入消息…' &&
            w.controller != null,
      );
      await tester.enterText(composer, '草稿仍然保留');
      await tester.pump(const Duration(milliseconds: 450));
      final savedDraft = await tester.runAsync(
        () => repo.loadDraft('alice.png', 'chat1'),
      );
      expect(savedDraft?.text, '草稿仍然保留');

      await tester.tap(find.byTooltip('跳转到楼层'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('跳转到楼层'), findsOneWidget);
      expect(find.text('共 120 楼'), findsOneWidget);
      final input = find.byKey(const ValueKey('jump-floor-input'));
      expect(input, findsOneWidget);
      expect(tester.widget<TextField>(input).controller?.text, '101');

      await tester.enterText(input, '51');
      await tester.tap(find.byKey(const ValueKey('jump-floor-confirm')));
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 120 &&
            state.debugWindowStart == 0 &&
            find
                .textContaining('floor 50 的正文', findRichText: true)
                .evaluate()
                .isNotEmpty &&
            (state.debugFirstVisibleFloor as int?) != null &&
            (state.debugFirstVisibleFloor as int) >= 48 &&
            (state.debugFirstVisibleFloor as int) <= 52,
        reason: '按楼层号跳转到 #51',
      );
      final first = state.debugFirstVisibleFloor as int?;
      expect(first, isNotNull);
      expect(first!, inInclusiveRange(48, 52));
      expect(
        (tester.widget(
          find.byKey(const ValueKey('reader-floor-50')),
        ) as dynamic).highlight,
        isTrue,
      );
      expect(tester.widget<TextField>(composer).controller?.text, '草稿仍然保留');
      final pendingList = await tester.runAsync(
        () => repo.listPendingForTarget('alice.png', 'chat1'),
      );
      expect(pendingList, isEmpty);
      expect(client.chatCalls, 1);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('楼层号非法或越界有提示且不跳转，首尾边界可到达', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-jump-invalid-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
      await _seed(db, _many(120));
    });
    final client = _FakeClient();
    final pending = Completer<List<ChatMessage>>();
    client.onChat = (_, _) => pending.future;
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(_readerApp(repo: repo, coordinator: coordinator));
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 20 &&
            state.debugFirstVisibleFloor == 100,
        reason: '尾窗首屏',
      );

      await tester.tap(find.byTooltip('跳转到楼层'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final input = find.byKey(const ValueKey('jump-floor-input'));
      const errorText = '请输入 1–120 之间的楼层号';

      for (final invalid in ['0', '121', 'abc']) {
        await tester.enterText(input, invalid);
        await tester.tap(find.byKey(const ValueKey('jump-floor-confirm')));
        await tester.pump();
        expect(find.text(errorText), findsOneWidget, reason: '非法输入 $invalid');
        expect(find.text('跳转到楼层'), findsOneWidget);
        expect(state.debugLoadedFloorCount, 20);
        expect(state.debugWindowStart, 100);
        expect(client.chatCalls, 1);
      }
      expect(
        await tester.runAsync(
          () => repo.listPendingForTarget('alice.png', 'chat1'),
        ),
        isEmpty,
      );

      await tester.tap(find.byKey(const ValueKey('jump-floor-cancel')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('跳转到楼层'), findsNothing);
      expect(state.debugLoadedFloorCount, 20);
      expect(state.debugWindowStart, 100);

      // 重新打开后用键盘“前往”提交最小边界 1，应补全缓存并定位第一楼。
      await tester.tap(find.byTooltip('跳转到楼层'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.enterText(input, '1');
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 120 &&
            state.debugWindowStart == 0 &&
            find
                .textContaining('floor 0 的正文', findRichText: true)
                .evaluate()
                .isNotEmpty &&
            (state.debugFirstVisibleFloor as int?) != null &&
            (state.debugFirstVisibleFloor as int) >= 0 &&
            (state.debugFirstVisibleFloor as int) <= 2,
        reason: '跳转到第 1 楼',
      );
      final first = state.debugFirstVisibleFloor as int?;
      expect(first, isNotNull);
      expect(first!, inInclusiveRange(0, 2));
      expect(
        (tester.widget(
          find.byKey(const ValueKey('reader-floor-0')),
        ) as dynamic).highlight,
        isTrue,
      );

      // 全量态再次打开：当前首楼预填，输入最大边界 120 应定位最后一楼。
      await tester.tap(find.byTooltip('跳转到楼层'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.widget<TextField>(input).controller?.text, '1');
      await tester.enterText(input, '120');
      await tester.tap(find.byKey(const ValueKey('jump-floor-confirm')));
      await _pumpUntil(
        tester,
        () =>
            find
                .textContaining('floor 119 的正文', findRichText: true)
                .evaluate()
                .isNotEmpty &&
            (state.debugFirstVisibleFloor as int?) != null &&
            (state.debugFirstVisibleFloor as int) > 100,
        reason: '跳转到最后一楼',
      );
      expect(
        (tester.widget(
          find.byKey(const ValueKey('reader-floor-119')),
        ) as dynamic).highlight,
        isTrue,
      );
      expect(
        await tester.runAsync(
          () => repo.listPendingForTarget('alice.png', 'chat1'),
        ),
        isEmpty,
      );
      expect(client.chatCalls, 1);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('弹窗期间在线快照缩短：确认越界目标提示当前总楼数且不跳转', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-jump-short-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
      await _seed(db, _many(120));
    });
    final client = _FakeClient();
    final pending = Completer<List<ChatMessage>>();
    client.onChat = (_, _) => pending.future;
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(_readerApp(repo: repo, coordinator: coordinator));
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 20 &&
            state.debugFirstVisibleFloor == 100,
        reason: '尾窗首屏',
      );

      await tester.tap(find.byTooltip('跳转到楼层'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final input = find.byKey(const ValueKey('jump-floor-input'));
      await tester.enterText(input, '101');
      await tester.pump();

      pending.complete(_many(60));
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 60 &&
            state.debugWindowStart == 0 &&
            state.debugTotalFloorCount == 60,
        reason: '在线快照缩短为 60 楼',
      );
      expect(find.text('跳转到楼层'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('jump-floor-confirm')));
      await _pumpUntil(
        tester,
        () => find.text('楼层 101 不存在，当前共 60 楼').evaluate().isNotEmpty,
        reason: '越界目标提示当前总楼数',
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('跳转到楼层'), findsNothing);
      final first = state.debugFirstVisibleFloor as int?;
      expect(first, isNotNull);
      expect(first!, greaterThan(40), reason: '未越界跳转，仍停留在新快照尾部附近');
      expect(find.textContaining('floor 0 的正文'), findsNothing);
      final target = find.byKey(const ValueKey('reader-floor-50'));
      if (target.evaluate().isNotEmpty) {
        expect((tester.widget(target) as dynamic).highlight, isFalse);
      }
      expect(
        await tester.runAsync(
          () => repo.listPendingForTarget('alice.png', 'chat1'),
        ),
        isEmpty,
      );
      expect(client.chatCalls, 1);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('补齐完整缓存期间在线快照替换：旧加载结果作废且不跳转到旧目标', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-jump-race-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
      await _seed(db, _many(120));
    });
    final client = _FakeClient();
    final pending = Completer<List<ChatMessage>>();
    client.onChat = (_, _) => pending.future;
    final repo = _GatedRepository(client: client, db: db, account: 'alice')
      ..gate = Completer<void>();
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(_readerApp(repo: repo, coordinator: coordinator));
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 20 &&
            state.debugFirstVisibleFloor == 100,
        reason: '尾窗首屏',
      );

      await tester.tap(find.byTooltip('跳转到楼层'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final input = find.byKey(const ValueKey('jump-floor-input'));
      await tester.enterText(input, '51');
      await tester.tap(find.byKey(const ValueKey('jump-floor-confirm')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(state.debugLoadedFloorCount, 20);
      expect(state.debugWindowStart, 100);

      pending.complete(_many(60));
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 60 &&
            state.debugWindowStart == 0 &&
            state.debugTotalFloorCount == 60,
        reason: '在线新快照替换窗口',
      );
      repo.gate!.complete();
      repo.gate = null;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));

      expect(state.debugLoadedFloorCount, 60);
      expect(state.debugWindowStart, 0);
      expect(state.debugTotalFloorCount, 60);
      final first = state.debugFirstVisibleFloor as int?;
      expect(first, isNotNull);
      expect(first!, greaterThan(40), reason: '应保持新快照尾部锚点，不跳到旧目标 #51');
      expect(find.textContaining('floor 50 的正文'), findsNothing);
      expect(find.textContaining('floor 0 的正文'), findsNothing);
      expect(
        await tester.runAsync(
          () => repo.listPendingForTarget('alice.png', 'chat1'),
        ),
        isEmpty,
      );
      expect(client.chatCalls, 1);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('缓存损坏行保留楼层占位，后续正文仍可阅读且同步后自愈', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-corrupt-row-');
    final dbPath = p.join(tempDir.path, 'state.db');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: dbPath);
      await _seed(db, [for (var i = 0; i < 5; i++) _msg(i)]);
      await db.close();
      final raw = await databaseFactory.openDatabase(dbPath);
      try {
        await raw.rawUpdate('UPDATE messages SET payload = ? WHERE idx = ?', [
          '{broken',
          1,
        ]);
      } finally {
        await raw.close();
      }
      db = await AppDb.open(path: dbPath);
    });
    final client = _FakeClient();
    final pending = Completer<List<ChatMessage>>();
    client.onChat = (_, _) => pending.future;
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(_readerApp(repo: repo, coordinator: coordinator));
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 5 &&
            find
                .textContaining('floor 4 的正文', findRichText: true)
                .evaluate()
                .isNotEmpty,
        reason: '损坏行之后的最新楼层仍渲染',
      );
      expect(
        find.textContaining('floor 0 的正文', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('floor 3 的正文', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('reader-floor-1')),
          matching: find.textContaining('本地缓存'),
        ),
        findsWidgets,
      );
      expect(client.chatCalls, 1, reason: '在线快照挂起时先展示可读缓存');

      pending.complete([for (var i = 0; i < 5; i++) _msg(i)]);
      await _pumpUntil(
        tester,
        () =>
            find
                .textContaining('floor 1 的正文', findRichText: true)
                .evaluate()
                .isNotEmpty &&
            find.textContaining('本地缓存').evaluate().isEmpty,
        reason: '在线快照替换损坏行后恢复真实正文',
      );
      expect(
        find.textContaining('floor 4 的正文', findRichText: true),
        findsOneWidget,
      );
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });
}
