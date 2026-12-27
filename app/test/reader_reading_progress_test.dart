import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/reading_progress.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/core/sync_coordinator.dart';
import 'package:st_go/features/chats/chats_page.dart';
import 'package:st_go/features/reader/reader_page.dart';
import 'package:st_go/features/reader/swipe.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

class _FakeClient extends SillyTavernClient {
  _FakeClient() : super(baseUrl: 'http://127.0.0.1:1');

  Future<List<ChatMessage>> Function(String avatar, String chat)? onChat;
  String chatVersion = 'v1';
  int enqueueCalls = 0;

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
    throw StateError('阅读进度只读恢复，不得向服务器写入');
  }

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async =>
      RemoteObserve(
        epoch: 'ep-1',
        serverVersion: '0.1.22',
        online: true,
        workerPresence: 'fresh',
        ready: true,
        jobs: const [],
        chatVersion: chatVersion,
      );

  @override
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) async {
    final handler = onChat;
    if (handler == null) return const [];
    return handler(avatar, chat);
  }
}

List<String> _texts(int count) => [
  for (var i = 0; i < count; i++) '第 $i 楼 正文。${'这是阅读进度测试用的长段落文字。' * 12}',
];

List<ChatMessage> _buildMessages(
  List<String> texts, {
  int imageOn = -1,
  bool imageReady = false,
}) => [
  for (var i = 0; i < texts.length; i++)
    () {
      final withImage = i == imageOn;
      final prompt = '<bbi_image prompt="猫">HIDDEN_PROMPT</bbi_image>';
      final body = withImage ? '${texts[i]}$prompt' : texts[i];
      final mesh = i.isEven ? '<content>$body</content>' : body;
      return ChatMessage(
        index: i,
        name: i.isEven ? 'Alice' : 'You',
        isUser: i.isOdd,
        sendDate: '2026-12-25 10:00:$i',
        mes: mesh,
        swipeId: 0,
        swipes: [mesh],
        raw: {
          'name': i.isEven ? 'Alice' : 'You',
          'is_user': i.isOdd,
          'send_date': '2026-12-25 10:00:$i',
          'mes': mesh,
          'swipe_id': 0,
          'swipes': [mesh],
          if (withImage)
            'extra': {
              'bbiImage': {
                '0': {
                  '猫': [
                    {
                      'status': imageReady ? 'ready' : 'pending',
                      'path': '/user/images/2026/late.png',
                      'prompt': prompt,
                      'slotSeq': 0,
                      'createdAt': 1,
                    },
                  ],
                },
              },
            },
        },
      );
    }(),
];

ReadingProgress _progressFor(
  List<ChatMessage> messages,
  int floor, {
  String account = 'alice',
  String? chat,
  int? viewedSwipe,
}) {
  final message = messages[floor];
  final shown = viewedSwipe ?? message.swipeId;
  final swipes = swipeTexts(message);
  return ReadingProgress(
    baseUrl: 'http://127.0.0.1:1',
    account: account,
    avatar: 'alice.png',
    chat: chat ?? 'chat1',
    floorIndex: floor,
    sendDate: message.sendDate,
    isUser: message.isUser,
    swipeId: message.swipeId,
    contentVersion: contentVersion(
      mes: message.mes,
      name: message.name,
      type: message.extraType,
    ),
    viewedSwipe: shown,
    viewedContentVersion: contentVersion(
      mes: swipes[shown],
      name: message.name,
      type: message.extraType,
    ),
    stableIdentity: true,
    anchorFraction: 0,
    totalFloors: messages.length,
    fetchedAt: 1,
    savedAt: DateTime.now().millisecondsSinceEpoch,
  );
}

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

Future<ReadingProgress?> _loadProgress(
  WidgetTester tester,
  StRepository repo, {
  String avatar = 'alice.png',
  String chat = 'chat1',
}) async {
  await tester.pump(const Duration(milliseconds: 20));
  return tester.runAsync<ReadingProgress?>(
    () => repo.loadReadingProgress(avatar, chat),
  );
}

Widget _readerApp(
  StRepository repo,
  SyncCoordinator coordinator, {
  Key? key,
  bool latest = false,
  int? focusFloor,
}) => ProviderScope(
  overrides: [
    repositoryProvider.overrideWithValue(repo),
    syncCoordinatorProvider.overrideWithValue(coordinator),
  ],
  child: MaterialApp(
    home: ReaderPage(
      key: key,
      avatar: 'alice.png',
      chat: 'chat1',
      latest: latest,
      focusFloor: focusFloor,
    ),
  ),
);

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  testWidgets('真实阅读器：首次打开落盘、停顿自动保存、离页重建自动恢复原楼', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reading-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final texts = _texts(20);
    final messages = _buildMessages(texts);
    await tester.runAsync(
      () => db.saveSnapshot(
        'http://127.0.0.1:1',
        'alice',
        'alice.png',
        'chat1',
        messages,
      ),
    );
    final client = _FakeClient()..onChat = (_, _) async => messages;
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(_readerApp(repo, coordinator));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('第 0 楼 正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏正文',
      );
      await tester.pump(const Duration(milliseconds: 900));
      var saved = await _loadProgress(tester, repo);
      expect(saved, isNotNull, reason: '首次打开聊天没有任何阅读位置');
      expect(saved!.floorIndex, 0);
      expect(saved.stableIdentity, isTrue);
      expect(saved.account, 'alice');
      expect(saved.totalFloors, 20);

      // 真实手势向上阅读约两楼，不手动刷新也不点保存；停顿 600ms 后自动落盘。
      await tester.drag(
        find.byType(ScrollablePositionedList),
        const Offset(0, -650),
      );
      await tester.pump(const Duration(milliseconds: 120));
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      final scrolledFloor = state.debugFirstVisibleFloor as int?;
      expect(scrolledFloor, isNotNull);
      expect(scrolledFloor!, greaterThan(0));
      saved = await _loadProgress(tester, repo);
      expect(
        saved!.floorIndex,
        lessThan(scrolledFloor),
        reason: '600ms 内只应记住上一位置，不能每帧同步写库',
      );
      await tester.pump(const Duration(milliseconds: 800));
      saved = await _loadProgress(tester, repo);
      expect(saved!.floorIndex, scrolledFloor);
      expect(saved.stableIdentity, isTrue);
      final savedFloor = saved.floorIndex;

      // 关闭再新开：不滚动也应自动回到刚才那楼，而不是第一楼。
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(
        _readerApp(repo, coordinator, key: const ValueKey('reopen')),
      );
      await _pumpUntil(tester, () {
        final current = tester.state(find.byType(ReaderPage)) as dynamic;
        return current.debugFirstVisibleFloor == savedFloor;
      }, reason: '重新打开自动恢复原楼');
      expect(
        find
            .textContaining('第 $savedFloor 楼 正文', findRichText: true)
            .evaluate(),
        isNotEmpty,
      );
      expect(
        find.textContaining('第 0 楼 正文', findRichText: true).evaluate(),
        isEmpty,
        reason: '恢复不应又落回第一楼',
      );
      final reopened = await _loadProgress(tester, repo);
      expect(reopened!.floorIndex, savedFloor);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('从对话页进入真实阅读器后立即返回，最近阅读立即更新', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reading-return-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final messages = _buildMessages(_texts(20));
    final client = _FakeClient()..onChat = (_, _) async => messages;
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(path: '/', builder: (_, _) => const ChatsPage()),
        GoRoute(
          path: '/chat',
          builder: (context, state) {
            final q = state.uri.queryParameters;
            return ReaderPage(
              key: ValueKey('return-test-${q['chat']}'),
              avatar: q['avatar'] ?? '',
              chat: q['chat'] ?? '',
              latest: q['latest'] == '1',
            );
          },
        ),
        GoRoute(
          path: '/character',
          builder: (_, _) => const Scaffold(body: Text('角色页')),
        ),
      ],
    );
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDbProvider.overrideWithValue(db),
            repositoryProvider.overrideWithValue(repo),
            syncCoordinatorProvider.overrideWithValue(coordinator),
            charactersProvider.overrideWith(
              (_) async => const [
                CharacterCard(
                  avatar: 'alice.png',
                  name: 'Alice',
                  chat: 'chat1',
                  dateLastChat: 100,
                ),
              ],
            ),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('最近阅读'), findsNothing);

      await tester.tap(find.text('Alice'));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('第 0 楼 正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '真实阅读器首屏',
        step: const Duration(milliseconds: 1),
        maxPumps: 550,
      );
      // 600ms 停顿计时器尚未到期就返回：离开时由真实阅读器落盘，
      // 对话页仍应在返回后立即显示这条最近阅读，而不是等待手动刷新。
      await tester.tap(find.byType(BackButton));
      await _pumpUntil(
        tester,
        () => find.text('最近阅读').evaluate().isNotEmpty,
        reason: '返回对话页立即出现最近阅读',
        maxPumps: 120,
      );
      expect(
        find.byKey(const ValueKey('recent-reading-alice.png-chat1')),
        findsOneWidget,
      );
      expect(find.textContaining('读到第 1 楼 / 共 20 楼'), findsOneWidget);
      final saved = await _loadProgress(tester, repo);
      expect(saved, isNotNull);
      expect(saved!.account, 'alice');
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      router.dispose();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('恢复遇到原楼正文已改：停在同一楼并提示，不跳底', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reading-edit-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final original = _buildMessages(_texts(20));
    final changedTexts = _texts(20);
    changedTexts[3] = '电脑端已经把第 3 楼正文改写了。${'更长的段落。' * 20}';
    final changed = _buildMessages(changedTexts);
    await tester.runAsync(() async {
      await db.saveReadingProgress(_progressFor(original, 3));
      await db.saveSnapshot(
        'http://127.0.0.1:1',
        'alice',
        'alice.png',
        'chat1',
        changed,
      );
    });
    final client = _FakeClient()..onChat = (_, _) async => changed;
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(_readerApp(repo, coordinator));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('电脑端已经把第 3 楼正文改写了', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '修改后的同楼正文',
      );
      expect(find.text('原楼内容或 swipe 已更新，已定位到同一楼'), findsOneWidget);
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      expect(state.debugFirstVisibleFloor, 3);
      expect(
        find.textContaining('第 19 楼 正文', findRichText: true).evaluate(),
        isEmpty,
        reason: '恢复目标为历史第 3 楼，不应强制跳底',
      );
      await tester.pump(const Duration(milliseconds: 800));
      final saved = await _loadProgress(tester, repo);
      expect(saved!.floorIndex, 3);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('主动阅读历史时电脑追加、编辑旧楼和迟到图不拉底；点新内容才到最新并保存', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reading-sync-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    var texts = _texts(20);
    var messages = _buildMessages(texts);
    await tester.runAsync(() async {
      await db.saveReadingProgress(_progressFor(messages, 4));
      await db.saveSnapshot(
        'http://127.0.0.1:1',
        'alice',
        'alice.png',
        'chat1',
        messages,
      );
    });
    final client = _FakeClient()..onChat = (_, _) async => messages;
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(_readerApp(repo, coordinator));
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () => state.debugFirstVisibleFloor == 4,
        reason: '先恢复至第 4 楼',
      );

      // 电脑端编辑旧楼并追加一楼：文字、正文变化都免刷新同步，但保持历史锚点。
      texts = [...texts, '第 20 楼 新回复。${'新内容正文。' * 20}'];
      final edited = [...texts];
      edited[0] = '第 0 楼 正文已被电脑改写。';
      texts = edited;
      messages = _buildMessages(texts);
      client.chatVersion = 'v2';
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 21 &&
            find.text('有新内容 (1)').evaluate().isNotEmpty,
        reason: '新楼同步与新内容提示',
      );
      expect(state.debugFirstVisibleFloor, 4);
      expect(
        find.textContaining('第 20 楼 新回复', findRichText: true).evaluate(),
        isEmpty,
      );
      await tester.pump(const Duration(milliseconds: 800));
      var saved = await _loadProgress(tester, repo);
      expect(saved!.floorIndex, 4, reason: '后台快照更新不是用户跳楼，不应覆盖历史进度');

      // 迟到图：同一尾楼先 pending 后 ready；前台在历史位置不应被拉到底。
      messages = _buildMessages(texts, imageOn: 20);
      client.chatVersion = 'v3';
      await tester.pump(const Duration(milliseconds: 180));
      expect(state.debugFirstVisibleFloor, 4);
      messages = _buildMessages(texts, imageOn: 20, imageReady: true);
      client.chatVersion = 'v4';
      await tester.pump(const Duration(milliseconds: 180));
      expect(state.debugFirstVisibleFloor, 4);
      saved = await _loadProgress(tester, repo);
      expect(saved!.floorIndex, 4);
      expect(
        find.textContaining('第 20 楼 新回复', findRichText: true).evaluate(),
        isEmpty,
      );

      // 只有明确点击“有新内容”才跳底，并把最新楼作为新阅读位置。
      await tester.tap(find.byKey(const ValueKey('reader-new-content')));
      await tester.pump();
      await _pumpUntil(
        tester,
        () => find
            .textContaining('第 20 楼 新回复', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '点击新内容后到最新楼',
      );
      await _pumpUntil(tester, () {
        final current = tester.state(find.byType(ReaderPage)) as dynamic;
        return current.debugFirstVisibleFloor != null &&
            (current.debugFirstVisibleFloor as int) >= 17;
      }, reason: '滚动到最新楼层停稳');
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      saved = await _loadProgress(tester, repo);
      final latestTop = state.debugFirstVisibleFloor as int;
      expect(latestTop, greaterThanOrEqualTo(17));
      expect(saved!.floorIndex, latestTop);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('显式最新/深链优先于旧记录；A/B 账号同服务器同聊天不串读', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reading-scope-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final messages = _buildMessages(_texts(20));
    await tester.runAsync(() async {
      await db.saveReadingProgress(_progressFor(messages, 2));
      await db.saveReadingProgress(_progressFor(messages, 12, account: 'bob'));
      await db.saveSnapshot(
        'http://127.0.0.1:1',
        'alice',
        'alice.png',
        'chat1',
        messages,
      );
      await db.saveSnapshot(
        'http://127.0.0.1:1',
        'bob',
        'alice.png',
        'chat1',
        messages,
      );
    });
    final client = _FakeClient()..onChat = (_, _) async => messages;
    final alice = StRepository(client: client, db: db, account: 'alice');
    final bob = StRepository(client: client, db: db, account: 'bob');
    final aliceCoordinator = SyncCoordinator(
      repo: alice,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final bobCoordinator = SyncCoordinator(
      repo: bob,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      // 显式“最新回复”忽略旧记录第 2 楼，直接到第 19 楼并记住新位置。
      await tester.pumpWidget(
        _readerApp(
          alice,
          aliceCoordinator,
          key: const ValueKey('latest'),
          latest: true,
        ),
      );
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            state.debugFirstVisibleFloor != null &&
            state.debugFirstVisibleFloor > 12,
        reason: '显式最新回复定位尾部',
      );
      await tester.pump(const Duration(milliseconds: 900));
      expect(
        find.textContaining('第 19 楼 正文', findRichText: true).evaluate(),
        isNotEmpty,
      );
      var saved = await _loadProgress(tester, alice);
      expect(saved!.floorIndex, greaterThanOrEqualTo(17));

      // 深链指定第 5 楼优先于旧记录；完成后把第 5 楼记为新位置。
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(
        _readerApp(
          alice,
          aliceCoordinator,
          key: const ValueKey('focus'),
          focusFloor: 5,
        ),
      );
      final focusState = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(tester, () {
        final current = tester.state(find.byType(ReaderPage)) as dynamic;
        final top = current.debugFirstVisibleFloor as int?;
        return top != null &&
            top >= 4 &&
            top <= 5 &&
            find
                .textContaining('第 5 楼 正文', findRichText: true)
                .evaluate()
                .isNotEmpty;
      }, reason: '深链定位第 5 楼');
      await tester.pump(const Duration(milliseconds: 900));
      saved = await _loadProgress(tester, alice);
      final focusTop = focusState.debugFirstVisibleFloor as int;
      expect(saved!.floorIndex, focusTop);
      expect(saved.floorIndex, inInclusiveRange(4, 5));

      // 同一服务器、同一角色/聊天名，切换到 bob：只能恢复 bob 自己的第 12 楼。
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(
        _readerApp(bob, bobCoordinator, key: const ValueKey('bob')),
      );
      final bobState = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            bobState.debugFirstVisibleFloor == 12 &&
            find
                .textContaining('第 12 楼 正文', findRichText: true)
                .evaluate()
                .isNotEmpty,
        reason: 'Bob 恢复自己的第 12 楼',
      );
      expect(
        bobState.debugFirstVisibleFloor,
        isNot(5),
        reason: '不能误用 alice 在同一聊天留下的进度',
      );
      final bobSaved = await _loadProgress(tester, bob);
      expect(bobSaved!.account, 'bob');
      expect(bobSaved.floorIndex, 12);
      final aliceStill = await _loadProgress(tester, alice);
      expect(aliceStill!.account, 'alice');
      expect(aliceStill.floorIndex, focusTop);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      aliceCoordinator.dispose();
      bobCoordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('进入后台立即落盘；离线重开从本账号缓存恢复且不发起服务器写入', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-reading-offline-',
    );
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final messages = _buildMessages(_texts(20));
    await tester.runAsync(
      () => db.saveSnapshot(
        'http://127.0.0.1:1',
        'alice',
        'alice.png',
        'chat1',
        messages,
      ),
    );
    final online = _FakeClient()..onChat = (_, _) async => messages;
    final repo = StRepository(client: online, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final offline = _FakeClient()
      ..onChat = (_, _) async => throw TimeoutException('offline');
    final offlineRepo = StRepository(client: offline, db: db, account: 'alice');
    final offlineCoordinator = SyncCoordinator(
      repo: offlineRepo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(
        _readerApp(repo, coordinator, key: const ValueKey('background')),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('第 0 楼 正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏正文',
      );
      await tester.pump(const Duration(milliseconds: 900));
      var saved = await _loadProgress(tester, repo);
      expect(saved!.floorIndex, 0);

      await tester.drag(
        find.byType(ScrollablePositionedList),
        const Offset(0, -900),
      );
      await tester.pump(const Duration(milliseconds: 100));
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      final movedFloor = state.debugFirstVisibleFloor as int;
      expect(movedFloor, greaterThan(0));
      saved = await _loadProgress(tester, repo);
      expect(saved!.floorIndex, lessThan(movedFloor), reason: '防抖期尚未到，不应已经落盘');

      // 不手动退出页面，直接进入后台：应立刻写回尚未到防抖期限的位置。
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      saved = await _loadProgress(tester, repo);
      expect(saved!.floorIndex, movedFloor);
      expect(saved.savedAt, greaterThan(0));
      expect(online.enqueueCalls, 0);
      final savedFloor = saved.floorIndex;

      // 关闭后离线重开：不能发网络写请求，也不应退回第一楼。
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(
        _readerApp(
          offlineRepo,
          offlineCoordinator,
          key: const ValueKey('offline'),
        ),
      );
      final offlineState = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            offlineState.debugFirstVisibleFloor == savedFloor &&
            find
                .textContaining('第 $savedFloor 楼 正文', findRichText: true)
                .evaluate()
                .isNotEmpty,
        reason: '离线时从本地缓存恢复原楼',
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(offlineState.debugFirstVisibleFloor, savedFloor);
      saved = await _loadProgress(tester, offlineRepo);
      expect(saved!.floorIndex, savedFloor);
      expect(online.enqueueCalls, 0);
      expect(offline.enqueueCalls, 0);
      expect(tester.takeException(), isNull);
    } finally {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      coordinator.dispose();
      offlineCoordinator.dispose();
      online.close();
      offline.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('显式最新打开后先看缓存历史：延迟到达的首份在线快照不再次拉底', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-latest-cache-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final messages = _buildMessages(_texts(20));
    await tester.runAsync(
      () => db.saveSnapshot(
        'http://127.0.0.1:1',
        'alice',
        'alice.png',
        'chat1',
        messages,
      ),
    );
    final gate = Completer<void>();
    var calls = 0;
    final client = _FakeClient()
      ..onChat = (_, _) async {
        calls++;
        if (calls == 1) await gate.future;
        return messages;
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
      await tester.pumpWidget(
        _readerApp(
          repo,
          coordinator,
          key: const ValueKey('latest-cache'),
          latest: true,
        ),
      );
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            state.debugFirstVisibleFloor != null &&
            (state.debugFirstVisibleFloor as int) > 12 &&
            calls == 1,
        reason: '缓存先显示并完成显式最新跳转',
      );
      expect(gate.isCompleted, isFalse, reason: '首份在线快照仍未到达');

      // 真实手势向上翻到历史区，随后才放行被延迟的首份在线快照。
      await tester.drag(
        find.byType(ScrollablePositionedList),
        const Offset(0, 1600),
      );
      await tester.pump(const Duration(milliseconds: 120));
      final scrolledTop = state.debugFirstVisibleFloor as int;
      expect(scrolledTop, lessThanOrEqualTo(12), reason: '已主动滚到历史区');
      await tester.pump(const Duration(milliseconds: 900));
      var saved = await _loadProgress(tester, repo);
      expect(saved!.floorIndex, scrolledTop);

      gate.complete();
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(
        state.debugFirstVisibleFloor,
        scrolledTop,
        reason: '在线首份快照应保留用户刚滚到的历史楼层，不能再跳回 latest',
      );
      await tester.pump(const Duration(milliseconds: 800));
      saved = await _loadProgress(tester, repo);
      expect(saved!.floorIndex, scrolledTop);
      expect(client.enqueueCalls, 0);
      expect(tester.takeException(), isNull);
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

  testWidgets('显式最新打开后主动读历史：连续两次后台变化都保持用户锚点', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-latest-sync-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    var texts = _texts(20);
    var messages = _buildMessages(texts);
    await tester.runAsync(
      () => db.saveSnapshot(
        'http://127.0.0.1:1',
        'alice',
        'alice.png',
        'chat1',
        messages,
      ),
    );
    final client = _FakeClient()..onChat = (_, _) async => messages;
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
        _readerApp(
          repo,
          coordinator,
          key: const ValueKey('latest-sync'),
          latest: true,
        ),
      );
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(
        tester,
        () =>
            state.debugFirstVisibleFloor != null &&
            (state.debugFirstVisibleFloor as int) > 12,
        reason: '首份在线快照定位最新',
      );
      await tester.pump(const Duration(milliseconds: 900));

      await tester.drag(
        find.byType(ScrollablePositionedList),
        const Offset(0, 1600),
      );
      await tester.pump(const Duration(milliseconds: 120));
      final historyTop = state.debugFirstVisibleFloor as int;
      expect(historyTop, lessThanOrEqualTo(12));
      await tester.pump(const Duration(milliseconds: 900));
      var saved = await _loadProgress(tester, repo);
      expect(saved!.floorIndex, historyTop);

      // 第一次后台变化：用户刚拖动过，本次正确保持历史位置。
      texts = [...texts, '第 20 楼 新回复。${'新内容正文。' * 20}'];
      messages = _buildMessages(texts);
      client.chatVersion = 'v2';
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 21 &&
            find.text('有新内容 (1)').evaluate().isNotEmpty,
        reason: '第一次后台追加',
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(state.debugFirstVisibleFloor, historyTop);

      // 第二次后台变化：旧实现会在上一份快照末尾清掉用户滚动标记，
      // 于是重新套用显式 latest 锚点，把读者拉回底部。
      texts = [...texts, '第 21 楼 新回复。${'新内容正文。' * 20}'];
      messages = _buildMessages(texts);
      client.chatVersion = 'v3';
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 22 &&
            find.text('有新内容 (2)').evaluate().isNotEmpty,
        reason: '第二次后台追加',
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(
        state.debugFirstVisibleFloor,
        historyTop,
        reason: '两次后台变化后仍应停在用户主动选择的历史位置',
      );
      await tester.pump(const Duration(milliseconds: 800));
      saved = await _loadProgress(tester, repo);
      expect(saved!.floorIndex, historyTop);
      expect(client.enqueueCalls, 0);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('深链目标首份快照晚到及后续变化均不打断已离开目标的读者', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-focus-sync-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    var texts = _texts(20);
    var messages = _buildMessages(texts);
    await tester.runAsync(
      () => db.saveSnapshot(
        'http://127.0.0.1:1',
        'alice',
        'alice.png',
        'chat1',
        messages,
      ),
    );
    final gate = Completer<void>();
    var calls = 0;
    final client = _FakeClient()
      ..onChat = (_, _) async {
        calls++;
        if (calls == 1) await gate.future;
        return messages;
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
      await tester.pumpWidget(
        _readerApp(
          repo,
          coordinator,
          key: const ValueKey('focus-cache'),
          focusFloor: 5,
        ),
      );
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await _pumpUntil(tester, () {
        final top = state.debugFirstVisibleFloor as int?;
        return top != null && top >= 4 && top <= 5 && calls == 1;
      }, reason: '缓存先定位深链目标');
      expect(gate.isCompleted, isFalse);

      // 用户沿时间线向新楼层滚走，离开通知/深链指定的第 5 楼。
      await tester.drag(
        find.byType(ScrollablePositionedList),
        const Offset(0, -1600),
      );
      await tester.pump(const Duration(milliseconds: 120));
      final movedTop = state.debugFirstVisibleFloor as int;
      expect(movedTop, greaterThan(7), reason: '用户已离开深链目标');
      await tester.pump(const Duration(milliseconds: 900));
      var saved = await _loadProgress(tester, repo);
      expect(saved!.floorIndex, movedTop);

      gate.complete();
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(
        state.debugFirstVisibleFloor,
        movedTop,
        reason: '首份在线快照不得把已滚走的用户拉回深链目标',
      );

      texts = [...texts, '第 20 楼 新回复。${'新内容正文。' * 20}'];
      messages = _buildMessages(texts);
      client.chatVersion = 'v2';
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 21 &&
            find.text('有新内容 (1)').evaluate().isNotEmpty,
        reason: '后台第一次追加',
      );
      expect(state.debugFirstVisibleFloor, movedTop);

      texts = [...texts, '第 21 楼 新回复。${'新内容正文。' * 20}'];
      messages = _buildMessages(texts);
      client.chatVersion = 'v3';
      await _pumpUntil(
        tester,
        () =>
            state.debugLoadedFloorCount == 22 &&
            find.text('有新内容 (2)').evaluate().isNotEmpty,
        reason: '后台第二次追加',
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(state.debugFirstVisibleFloor, movedTop);
      await tester.pump(const Duration(milliseconds: 800));
      saved = await _loadProgress(tester, repo);
      expect(saved!.floorIndex, movedTop);
      expect(client.enqueueCalls, 0);
      expect(tester.takeException(), isNull);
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
}
