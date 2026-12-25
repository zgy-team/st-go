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
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

class _FakeClient extends SillyTavernClient {
  _FakeClient() : super(baseUrl: 'http://127.0.0.1:1');

  Future<RemoteObserve> Function(RemoteTarget target)? onObserve;
  Future<List<ChatMessage>> Function(String avatar, String chat)? onChat;
  Future<RemoteJob> Function({
    required RemoteTarget target,
    required String epoch,
    required String requestId,
    required String action,
    String? text,
    FloorRef? ref,
    RemoteTarget? destination,
  })?
  onEnqueue;

  int observeCalls = 0;
  int chatCalls = 0;
  int enqueueCalls = 0;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async {
    observeCalls++;
    final f = onObserve;
    if (f == null) return _obs(chatVersion: 'v0');
    return f(target);
  }

  @override
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) async {
    chatCalls++;
    final f = onChat;
    if (f == null) return _msgs(const ['默认']);
    return f(avatar, chat);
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
    final f = onEnqueue;
    if (f == null) {
      return _job(requestId, RemoteJobStates.queued);
    }
    return f(
      target: target,
      epoch: epoch,
      requestId: requestId,
      action: action,
      text: text,
      ref: ref,
      destination: destination,
    );
  }
}

RemoteObserve _obs({
  String chatVersion = 'v1',
  String epoch = 'ep-1',
  String serverVersion = '0.1.22',
  List<RemoteJob> jobs = const [],
  String workerPresence = 'fresh',
  bool online = true,
  bool ready = true,
}) => RemoteObserve(
  epoch: epoch,
  serverVersion: serverVersion,
  online: online,
  workerPresence: workerPresence,
  ready: ready,
  jobs: jobs,
  chatVersion: chatVersion,
);

List<ChatMessage> _msgs(
  List<String> texts, {
  int imageOn = -1,
  bool imageReady = false,
}) => [
  for (var i = 0; i < texts.length; i++)
    () {
      // AI 楼按真实插件格式带正文标签；阅读器默认只显示 <content> 里的正文。
      final mesh = i.isEven ? '<content>${texts[i]}</content>' : texts[i];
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
          if (i == imageOn)
            'extra': {
              'bbiImage': [
                {
                  'status': imageReady ? 'ready' : 'pending',
                  'path': '/user/images/2026/late.png',
                },
              ],
            },
        },
      );
    }(),
];

RemoteJob _job(String id, String state, {int updated = 1}) => RemoteJob(
  id: id,
  action: RemoteActions.send,
  state: state,
  created: 1,
  updated: updated,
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

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  testWidgets('阅读器免刷新接收文字、电脑主动更新和迟到图，保留草稿与搜索', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-live-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    var version = 'v0';
    String? jobId;
    var jobState = RemoteJobStates.queued;
    var jobUpdated = 1;
    var texts = const ['初始文字'];
    var imageReady = false;

    List<ChatMessage> current() => _msgs(
      texts,
      imageOn: imageReady ? texts.length - 1 : -1,
      imageReady: imageReady,
    );

    client.onObserve = (t) async => _obs(
      chatVersion: version,
      jobs: [if (jobId != null) _job(jobId!, jobState, updated: jobUpdated)],
    );
    client.onChat = (a, c) async => current();
    client.onEnqueue =
        ({
          required RemoteTarget target,
          required String epoch,
          required String requestId,
          required String action,
          String? text,
          FloorRef? ref,
          RemoteTarget? destination,
        }) async {
          jobId = requestId;
          jobState = RemoteJobStates.queued;
          jobUpdated = 1;
          version = 'v3';
          texts = ['初始文字', '电脑主动回复', text ?? ''];
          return _job(requestId, RemoteJobStates.queued);
        };

    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            repositoryProvider.overrideWithValue(repo),
            syncCoordinatorProvider.overrideWithValue(coordinator),
          ],
          child: const MaterialApp(
            home: ReaderPage(avatar: 'alice.png', chat: 'chat1'),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('初始文字', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏快照',
      );

      final composer = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.hintText == '输入消息…' &&
            w.controller != null,
      );
      expect(composer, findsOneWidget);
      await tester.enterText(composer, '草稿也要发出去');
      await tester.pump(const Duration(milliseconds: 450));
      final savedDraft = await tester.runAsync(
        () => repo.loadDraft('alice.png', 'chat1'),
      );
      expect(savedDraft?.text, '草稿也要发出去');

      // 电脑端主动新增一楼：打开搜索并输入关键词，新结果应自动出现，草稿不丢。
      await tester.tap(find.byTooltip('搜索消息'));
      await tester.pump();
      final searchBox = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '搜索消息…',
      );
      expect(searchBox, findsOneWidget);
      await tester.enterText(searchBox, '电脑主动');
      await tester.pump();
      expect(find.text('本地快照里没有找到这个词'), findsOneWidget);

      version = 'v2';
      texts = ['初始文字', '电脑主动回复'];
      await _pumpUntil(
        tester,
        () => find.text('本地快照里没有找到这个词').evaluate().isEmpty,
        reason: '电脑主动更新的搜索结果',
      );
      expect(find.textContaining('电脑主动回复', findRichText: true), findsWidgets);
      expect(searchBox, findsOneWidget);
      expect(
        tester.widget<TextField>(searchBox).controller?.text,
        '电脑主动',
        reason: '快照更新不覆盖正在输入的搜索词',
      );

      // 关闭搜索后草稿仍在输入框里。
      await tester.tap(find.byTooltip('搜索消息'));
      await tester.pump();
      expect(tester.widget<TextField>(composer).controller?.text, '草稿也要发出去');

      // 真实点击发送：等待入队、轮询到文字回复，消息无需刷新出现。
      await tester.tap(find.byTooltip('发送'));
      await _pumpUntil(
        tester,
        () =>
            find
                .textContaining('草稿也要发出去', findRichText: true)
                .evaluate()
                .isNotEmpty &&
            find
                .textContaining('排队中', findRichText: true)
                .evaluate()
                .isNotEmpty,
        reason: '用户楼与排队状态',
      );
      expect(client.enqueueCalls, 1);
      expect(
        tester.widget<TextField>(composer).controller?.text,
        isEmpty,
        reason: '入队回执成功后清空输入框',
      );
      await tester.pump(const Duration(milliseconds: 60));
      final clearedDraft = await tester.runAsync(
        () => repo.loadDraft('alice.png', 'chat1'),
      );
      expect(clearedDraft, isNull);

      jobState = RemoteJobStates.claimed;
      jobUpdated = 2;
      await _pumpUntil(
        tester,
        () => find
            .textContaining('电脑已接单', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: 'claimed 状态',
      );

      jobState = RemoteJobStates.replied;
      jobUpdated = 3;
      version = 'v4';
      texts = ['初始文字', '电脑主动回复', '草稿也要发出去', '回复文字'];
      await _pumpUntil(
        tester,
        () => find
            .textContaining('回复文字', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '文字回复免刷新出现',
      );
      expect(find.textContaining('电脑已回复', findRichText: true), findsWidgets);

      // 迟到图：任务到 done 时同一楼补齐 ready 图；界面不刷新且缓存随之更新。
      jobState = RemoteJobStates.done;
      jobUpdated = 4;
      version = 'v5';
      imageReady = true;
      await _pumpUntil(
        tester,
        () => find
            .textContaining('已完成', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: 'done 状态',
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('回复文字', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '迟到图版本仍显示正文',
      );
      await tester.pump(const Duration(milliseconds: 80));
      final cached = await tester.runAsync(
        () => repo.cachedChat('alice.png', 'chat1'),
      );
      expect(cached, isNotNull);
      final cachedImages =
          ((cached!.messages.last.raw['extra'] as Map)['bbiImage'] as List);
      expect((cachedImages.first as Map)['status'], 'ready');
      expect(client.enqueueCalls, 1, reason: '整个过程只发送一次');
      expect(find.textContaining('初始文字', findRichText: true), findsOneWidget);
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
