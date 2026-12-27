import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/app/router.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/network_status.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/core/sync_coordinator.dart';
import 'package:st_go/features/reader/chat_image.dart';
import 'package:st_go/features/reader/reader_page.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:st_render_assets/st_render_assets.dart';

final Uint8List _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

DisplayRegexConfig _searchRenameRule(String replacement) => DisplayRegexConfig(
  scripts: [
    DisplayRegexScript(
      id: 'rename',
      name: 'rename',
      findRegex: '/原始代号/g',
      replaceString: replacement,
      placement: [regexPlacementAiOutput],
      markdownOnly: true,
    ),
  ],
);

class _SearchRegexNotifier extends Notifier<DisplayRegexConfig> {
  @override
  DisplayRegexConfig build() => _searchRenameRule('公开词');

  void rename(String replacement) {
    state = _searchRenameRule(replacement);
  }
}

final _searchRegexProvider =
    NotifierProvider<_SearchRegexNotifier, DisplayRegexConfig>(
      _SearchRegexNotifier.new,
    );

class _FakeNetwork implements NetworkStatusSource {
  bool online = true;
  final _changes = StreamController<bool>.broadcast();

  @override
  Future<bool> current() async => online;

  @override
  Stream<bool> get changes => _changes.stream;

  void set(bool value) {
    online = value;
    _changes.add(value);
  }

  Future<void> close() => _changes.close();
}

class _FakeClient extends SillyTavernClient {
  _FakeClient() : super(baseUrl: 'http://127.0.0.1:1');

  Future<RemoteObserve> Function(RemoteTarget target)? onObserve;
  Future<List<ChatMessage>> Function(String avatar, String chat)? onChat;
  Future<RemoteJob?> Function({
    required RemoteTarget target,
    required String epoch,
    required String requestId,
  })?
  onRecovery;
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
  int recoveryCalls = 0;
  int imageFetches = 0;

  @override
  Future<Uint8List?> fetchChatImage(
    String path, {
    ChatImageRequest? request,
  }) async {
    imageFetches++;
    return _pngBytes;
  }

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
  Future<RemoteJob?> remoteRecoveryStatus({
    required RemoteTarget target,
    required String epoch,
    required String requestId,
  }) async {
    recoveryCalls++;
    final f = onRecovery;
    if (f == null) return null;
    return f(target: target, epoch: epoch, requestId: requestId);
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

RemoteJob _job(String id, String state, {int updated = 1}) => RemoteJob(
  id: id,
  action: RemoteActions.send,
  state: state,
  created: 1,
  updated: updated,
);

/// 模拟草稿读取被数据库/磁盘延迟，其余仓库行为保持真实。
class _DelayedDraftRepository extends StRepository {
  _DelayedDraftRepository({
    required super.client,
    required super.db,
    required super.account,
  });

  Completer<void>? draftGate;

  @override
  Future<({String text, int updatedAt})?> loadDraft(
    String avatar,
    String chat,
  ) async {
    final gate = draftGate;
    if (gate != null) {
      draftGate = null;
      await gate.future;
    }
    return super.loadDraft(avatar, chat);
  }
}

final _activeRepoProvider =
    NotifierProvider<_ActiveRepoNotifier, StRepository?>(
      _ActiveRepoNotifier.new,
    );

class _ActiveRepoNotifier extends Notifier<StRepository?> {
  @override
  StRepository? build() => null;

  void select(StRepository? repo) => state = repo;
}

final _activeCoordinatorProvider =
    NotifierProvider<_ActiveCoordinatorNotifier, SyncCoordinator?>(
      _ActiveCoordinatorNotifier.new,
    );

class _ActiveCoordinatorNotifier extends Notifier<SyncCoordinator?> {
  @override
  SyncCoordinator? build() => null;

  void select(SyncCoordinator? coordinator) => state = coordinator;
}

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

  test('应用路由挂载阅读器路由观察者', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final router = container.read(routerProvider);
    expect(router.observers, contains(readerRouteObserver));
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
    final imageCache = ChatImageCache(
      scope: 'test',
      fetch: client.fetchChatImage,
    );

    var version = 'v0';
    String? jobId;
    var jobState = RemoteJobStates.queued;
    var jobUpdated = 1;
    var texts = const ['初始文字'];
    var showImage = false;
    var imageReady = false;

    List<ChatMessage> current() => _msgs(
      texts,
      imageOn: showImage ? texts.length - 1 : -1,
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
      showImage = true;
      imageReady = false;
      await _pumpUntil(
        tester,
        () => find
            .textContaining('回复文字', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '文字回复免刷新出现',
      );
      expect(find.textContaining('电脑已回复', findRichText: true), findsWidgets);
      // 文字先到、图片仍是 pending：正文和“尚未就绪”提示出现，不请求图片。
      expect(
        find.text('配图尚未就绪，稍后会自动更新'),
        findsOneWidget,
        reason: '迟到图 pending 时给出明确提示',
      );
      expect(client.imageFetches, 0);
      await tester.pump(const Duration(milliseconds: 80));
      final readerState = tester.state(find.byType(ReaderPage)) as dynamic;
      final keysBeforeLateImage =
          readerState.debugRequestKeyComputations as int;
      expect(keysBeforeLateImage, greaterThan(0));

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
            .byKey(
              const ValueKey('chat-image-bytes-3-0-/user/images/2026/late.png'),
            )
            .evaluate()
            .isNotEmpty,
        reason: '迟到图免刷新渲染',
      );
      await tester.pump(const Duration(milliseconds: 80));
      expect(
        readerState.debugRequestKeyComputations,
        keysBeforeLateImage,
        reason: '迟到图片快照不应让未变化楼层重新哈希显示请求',
      );
      expect(find.text('配图尚未就绪，稍后会自动更新'), findsNothing);
      expect(find.textContaining('HIDDEN_PROMPT'), findsNothing);
      expect(client.imageFetches, 1, reason: '同一路径只下载一次');
      await tester.pump(const Duration(milliseconds: 80));
      final cached = await tester.runAsync(
        () => repo.cachedChat('alice.png', 'chat1'),
      );
      expect(cached, isNotNull);
      final bucket =
          ((cached!.messages.last.raw['extra'] as Map)['bbiImage'] as Map);
      final cachedImages = (bucket['0'] as Map)['猫'] as List;
      expect((cachedImages.first as Map)['status'], 'ready');
      expect(client.enqueueCalls, 1, reason: '整个过程只发送一次');
      expect(find.textContaining('初始文字', findRichText: true), findsOneWidget);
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

  testWidgets('阅读器同楼多图：相同路径合并下载，部分未就绪显示剩余提示', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-images-');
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
    final imageCache = ChatImageCache(
      scope: 'test',
      fetch: client.fetchChatImage,
    );

    const promptA = '<bbi_image prompt="A">HIDDEN_A</bbi_image>';
    const promptB = '<bbi_image prompt="B">HIDDEN_B</bbi_image>';
    const promptC = '<bbi_image prompt="C">HIDDEN_C</bbi_image>';
    const samePath = '/user/images/2026/same.png';
    final mes = '<content>多图正文$promptA$promptB$promptC</content>';
    final message = ChatMessage(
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
        'extra': {
          'bbiImage': {
            '0': {
              'a': [
                {
                  'status': 'ready',
                  'path': samePath,
                  'prompt': promptA,
                  'slotSeq': 0,
                  'createdAt': 1,
                },
              ],
              'b': [
                {
                  'status': 'ready',
                  'path': samePath,
                  'prompt': promptB,
                  'slotSeq': 1,
                  'createdAt': 1,
                },
              ],
              'c': [
                {
                  'status': 'pending',
                  'path': '/user/images/2026/c.png',
                  'prompt': promptC,
                  'slotSeq': 2,
                  'createdAt': 1,
                },
              ],
            },
          },
        },
      },
    );
    client.onObserve = (_) async => _obs(chatVersion: 'v1');
    client.onChat = (a, c) async => [message];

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
            .textContaining('多图正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '多图楼正文',
      );
      await _pumpUntil(
        tester,
        () =>
            find
                .byKey(const ValueKey('chat-image-bytes-0-0-$samePath'))
                .evaluate()
                .isNotEmpty &&
            find
                .byKey(const ValueKey('chat-image-bytes-0-1-$samePath'))
                .evaluate()
                .isNotEmpty,
        reason: '两张同路径配图都渲染',
      );
      expect(find.byType(ChatImageTile), findsNWidgets(2));
      expect(find.text('还有 1 张配图尚未就绪，稍后会自动更新'), findsOneWidget);
      expect(find.textContaining('HIDDEN_'), findsNothing);
      expect(client.imageFetches, 1, reason: '同楼相同路径并发只下载一次');
      expect(find.textContaining('多图正文', findRichText: true), findsOneWidget);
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

  testWidgets('电脑追加新楼层时累计提示新内容，不打断阅读，点击后定位最新', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-new-');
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

    var version = 'v1';
    var texts = const ['第一楼正文', '第二楼正文'];
    client.onObserve = (_) async => _obs(chatVersion: version);
    client.onChat = (a, c) async => _msgs(texts);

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
            .textContaining('第一楼正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏快照',
      );
      expect(
        find.byKey(const ValueKey('reader-new-content')),
        findsNothing,
        reason: '初始加载不显示新内容提示',
      );

      // 电脑端追加一楼：不强制跳底，显示可点击的新内容提示。
      version = 'v2';
      texts = const ['第一楼正文', '第二楼正文', '第三楼：电脑刚写的'];
      await _pumpUntil(
        tester,
        () => find.text('有新内容 (1)').evaluate().isNotEmpty,
        reason: '首条追加提示',
      );
      expect(find.text('第一楼正文', findRichText: true), findsOneWidget);

      // 用户还在历史位置时再次追加：累计提示数量，不丢失未读。
      version = 'v3';
      texts = const ['第一楼正文', '第二楼正文', '第三楼：电脑刚写的', '第四楼：继续追加'];
      await _pumpUntil(
        tester,
        () => find.text('有新内容 (2)').evaluate().isNotEmpty,
        reason: '累计追加提示',
      );

      await tester.tap(find.byKey(const ValueKey('reader-new-content')));
      await tester.pump();
      await _pumpUntil(
        tester,
        () =>
            find.byKey(const ValueKey('reader-new-content')).evaluate().isEmpty,
        reason: '点击后清除提示',
      );
      await tester.pump(const Duration(milliseconds: 400));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('第四楼：继续追加', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '点击定位最新楼层',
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

  testWidgets('阅读器真实入口：离线显示横幅并暂停轮询，恢复网络后免刷新自动同步', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-offline-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    final network = _FakeNetwork();
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      network: network,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    var version = 'v1';
    var texts = const ['第一楼正文', '第二楼正文'];
    client.onObserve = (_) async => _obs(chatVersion: version);
    client.onChat = (a, c) async => _msgs(texts);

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
            .textContaining('第一楼正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏快照',
      );
      expect(find.textContaining('网络已断开'), findsNothing);

      network.set(false);
      await _pumpUntil(
        tester,
        () => find.textContaining('网络已断开').evaluate().isNotEmpty,
        reason: '离线横幅出现',
      );
      expect(find.text('网络已断开 · 显示本地缓存，恢复后会自动同步'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 60));
      final offlineObserves = client.observeCalls;
      await tester.pump(const Duration(milliseconds: 160));
      expect(client.observeCalls, offlineObserves, reason: '离线不再定时 observe');
      expect(find.textContaining('第一楼正文', findRichText: true), findsOneWidget);

      // 服务端在离线期间变化；恢复网络后由协调器自动完整对账，不点刷新。
      version = 'v2';
      texts = const ['第一楼正文', '第二楼正文', '联网后自动补上的第三楼'];
      network.set(true);
      await _pumpUntil(
        tester,
        () => find
            .textContaining('联网后自动补上的第三楼', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '恢复网络后免刷新同步',
      );
      expect(find.textContaining('网络已断开'), findsNothing);
      expect(coordinator.isOnline, isTrue);
      expect(
        coordinator.latestError(
          const RemoteTarget(avatar: 'alice.png', chat: 'chat1'),
        ),
        isNull,
      );
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      await network.close();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('阅读器离线时手动刷新清除加载条、恢复刷新按钮且不发起网络 observe', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-reader-offline-refresh-',
    );
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    final network = _FakeNetwork();
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      network: network,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    client.onObserve = (_) async => _obs(chatVersion: 'v1');
    client.onChat = (a, c) async => _msgs(const ['离线缓存正文']);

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
            .textContaining('离线缓存正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏快照',
      );
      network.set(false);
      await _pumpUntil(
        tester,
        () => find.textContaining('网络已断开').evaluate().isNotEmpty,
        reason: '离线横幅出现',
      );
      await tester.pump(const Duration(milliseconds: 60));
      final offlineObserves = client.observeCalls;
      final refresh = find.widgetWithIcon(IconButton, Icons.refresh);
      expect(refresh, findsOneWidget);
      expect(
        tester.widget<IconButton>(refresh).onPressed,
        isNotNull,
        reason: '离线进入后刷新按钮应可点击',
      );
      await tester.tap(refresh);
      await tester.pump();
      await _pumpUntil(
        tester,
        () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
        reason: '离线手动刷新后清除加载进度条',
      );
      expect(
        tester.widget<IconButton>(refresh).onPressed,
        isNotNull,
        reason: '离线手动刷新后刷新按钮必须恢复可用',
      );
      expect(
        client.observeCalls,
        offlineObserves,
        reason: '已知离线时手动刷新不发起网络 observe',
      );
      expect(find.textContaining('网络已断开'), findsOneWidget);
      expect(find.textContaining('离线缓存正文', findRichText: true), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      await network.close();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('快照只改一楼或尾部追加时，未变化楼层复用 Widget 不重建', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-rebuild-');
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

    var version = 'v1';
    var texts = const ['甲楼正文', '乙楼正文', '丙楼正文'];
    client.onObserve = (_) async => _obs(chatVersion: version);
    client.onChat = (a, c) async => _msgs(texts);
    debugResetReaderMessageTileBuilds();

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
            .textContaining('丙楼正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏三楼下发',
      );
      expect(debugReaderMessageTileBuilds[0], greaterThan(0));
      expect(debugReaderMessageTileBuilds[1], greaterThan(0));
      expect(debugReaderMessageTileBuilds[2], greaterThan(0));
      final state = tester.state(find.byType(ReaderPage));
      expect((state as dynamic).debugTileCacheLength as int, greaterThan(0));
      await tester.pump(const Duration(milliseconds: 40));

      // 只改第二楼：其余两楼的 Widget 实例应原样复用，Element 不重建。
      debugResetReaderMessageTileBuilds();
      final missesBeforeEdit = (state as dynamic).debugRenderCacheMisses as int;
      version = 'v2';
      texts = const ['甲楼正文', '乙楼正文已编辑', '丙楼正文'];
      await _pumpUntil(
        tester,
        () => find
            .textContaining('乙楼正文已编辑', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '更新第二楼',
      );
      expect(debugReaderMessageTileBuilds[1], greaterThan(0));
      expect(debugReaderMessageTileBuilds[0] ?? 0, 0, reason: '第一楼内容未变，不应重建');
      expect(debugReaderMessageTileBuilds[2] ?? 0, 0, reason: '第三楼内容未变，不应重建');
      expect(
        (state as dynamic).debugRenderCacheMisses - missesBeforeEdit,
        1,
        reason: '只改一楼时只有该楼重新投影/清洗',
      );
      expect(find.textContaining('甲楼正文', findRichText: true), findsWidgets);
      expect(find.textContaining('丙楼正文', findRichText: true), findsWidgets);

      // 尾部追加一楼：已显示的旧楼继续复用，只构建新楼。
      debugResetReaderMessageTileBuilds();
      final missesBeforeAppend =
          (state as dynamic).debugRenderCacheMisses as int;
      version = 'v3';
      texts = const ['甲楼正文', '乙楼正文已编辑', '丙楼正文', '丁楼新回复'];
      await _pumpUntil(
        tester,
        () => find
            .textContaining('丁楼新回复', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '尾部追加第四楼',
      );
      expect(debugReaderMessageTileBuilds[3], greaterThan(0));
      for (final unchanged in [0, 1, 2]) {
        expect(
          debugReaderMessageTileBuilds[unchanged] ?? 0,
          0,
          reason: '尾部追加时旧楼 $unchanged 不应重建',
        );
      }
      expect(
        (state as dynamic).debugRenderCacheMisses - missesBeforeAppend,
        1,
        reason: '追加新楼不改变普通正则下旧楼输出，只有新楼需要渲染',
      );
      expect(find.textContaining('有新内容 (1)'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('重复构建不重复哈希未变化楼层的长正文，编辑后仅新输入重算', (tester) async {
    tester.view.physicalSize = const Size(390, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-keys-');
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
    final longA = '甲楼长正文${'甲' * 300}';
    final longB = '乙楼长正文${'乙' * 300}';
    final longC = '丙楼长正文${'丙' * 300}';
    var version = 'v1';
    var texts = [longA, longB, longC];
    client.onObserve = (_) async => _obs(chatVersion: version);
    client.onChat = (a, c) async => _msgs(texts);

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
      await _pumpUntil(tester, () {
        final state = tester.state(find.byType(ReaderPage)) as dynamic;
        return (state.debugLoadedFloorCount as int) >= 3 &&
            (state.debugRequestKeyComputations as int) >= 3;
      }, reason: '首屏三楼下发并初始化请求 key');
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await tester.pump(const Duration(milliseconds: 40));
      final keysBefore = state.debugRequestKeyComputations as int;
      final missesBefore = state.debugRenderCacheMisses as int;

      // 真实阅读器重建（打开再关闭搜索栏会 setState 并重新构建楼层列表）：
      // 未变化楼层的请求/key 应直接复用。
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.byTooltip('搜索消息'));
        await tester.pump();
        await tester.tap(find.byTooltip('搜索消息'));
        await tester.pump();
      }
      expect(
        state.debugRequestKeyComputations,
        keysBefore,
        reason: '输入重建时不应重新对未变化长正文做 FNV',
      );
      expect(state.debugRenderCacheMisses, missesBefore);
      expect(find.textContaining('丙楼长正文', findRichText: true), findsWidgets);

      // 电脑编辑第二楼后，消息对象已变化：请求 key 必须重算并出现一次新的渲染。
      version = 'v2';
      final editedB = '乙楼已编辑${'乙' * 300}';
      texts = [longA, editedB, longC];
      await _pumpUntil(
        tester,
        () => find
            .textContaining('乙楼已编辑', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '快照更新第二楼长正文',
      );
      expect(
        state.debugRenderCacheMisses - missesBefore,
        1,
        reason: '只有正文变化的第二楼需要重新投影/清洗',
      );
      final keysAfterEdit = state.debugRequestKeyComputations as int;
      expect(keysAfterEdit, greaterThan(keysBefore));
      await tester.tap(find.byTooltip('搜索消息'));
      await tester.pump();
      await tester.tap(find.byTooltip('搜索消息'));
      await tester.pump();
      expect(
        state.debugRequestKeyComputations,
        keysAfterEdit,
        reason: '编辑后的下一轮输入重建仍应复用已算出的请求 key',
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

  testWidgets('minDepth 0 的显示正则下电脑追加新楼只渲染并哈希新增楼层', (tester) async {
    tester.view.physicalSize = const Size(390, 1500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-depth-');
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
    final unboundedMinZero = DisplayRegexConfig(
      scripts: [
        DisplayRegexScript(
          id: 'rename',
          name: 'rename',
          findRegex: '/原始代号/g',
          replaceString: '公开词',
          placement: [regexPlacementAiOutput],
          markdownOnly: true,
          minDepth: 0,
        ),
      ],
    );
    var version = 'v1';
    var texts = const ['原始代号甲', '用户乙', '原始代号丙'];
    client.onObserve = (_) async => _obs(chatVersion: version);
    client.onChat = (a, c) async => _msgs(texts);

    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            repositoryProvider.overrideWithValue(repo),
            syncCoordinatorProvider.overrideWithValue(coordinator),
            displayRegexProvider.overrideWith((ref) => unboundedMinZero),
          ],
          child: const MaterialApp(
            home: ReaderPage(avatar: 'alice.png', chat: 'chat1'),
          ),
        ),
      );
      await _pumpUntil(tester, () {
        final state = tester.state(find.byType(ReaderPage)) as dynamic;
        return (state.debugLoadedFloorCount as int) >= 3 &&
            (state.debugRequestKeyComputations as int) >= 3 &&
            find
                .textContaining('公开词丙', findRichText: true)
                .evaluate()
                .isNotEmpty;
      }, reason: '首屏三楼下发并应用 minDepth 0 显示正则');
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await tester.pump(const Duration(milliseconds: 40));
      final keysBefore = state.debugRequestKeyComputations as int;
      final missesBefore = state.debugRenderCacheMisses as int;

      // 电脑追加用户楼 + 新 AI 楼：所有旧楼 depth 顺移，但 minDepth 0
      // 对非系统楼层不构成过滤，旧楼正文输出和请求 key 都不应变化。
      debugResetReaderMessageTileBuilds();
      version = 'v2';
      texts = const ['原始代号甲', '用户乙', '原始代号丙', '用户丁', '原始代号戊'];
      await _pumpUntil(
        tester,
        () => find
            .textContaining('公开词戊', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '尾部追加两楼并应用显示正则',
      );
      expect(find.textContaining('公开词甲', findRichText: true), findsWidgets);
      expect(find.textContaining('公开词丙', findRichText: true), findsWidgets);
      expect(
        (state.debugRenderCacheMisses as int) - missesBefore,
        2,
        reason: '追加两楼只应渲染新增楼层，旧 AI 楼 depth 顺移不得造成渲染未命中',
      );
      expect(
        (state.debugRequestKeyComputations as int) - keysBefore,
        2,
        reason: 'minDepth 0 下旧楼层 depth 顺移不得重新哈希长正文',
      );
      for (final unchanged in [0, 1, 2]) {
        expect(
          debugReaderMessageTileBuilds[unchanged] ?? 0,
          0,
          reason: '尾部追加时旧楼 $unchanged 不应重建',
        );
      }
      expect(find.textContaining('有新内容 (2)'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('minDepth 1 的显示正则下电脑追加新楼仍按新深度免刷新重渲染', (tester) async {
    tester.view.physicalSize = const Size(390, 1500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-depth1-');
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
    final depthSensitive = DisplayRegexConfig(
      scripts: [
        DisplayRegexScript(
          id: 'rename',
          name: 'rename',
          findRegex: '/原始代号/g',
          replaceString: '公开词',
          placement: [regexPlacementAiOutput],
          markdownOnly: true,
          minDepth: 1,
        ),
      ],
    );
    var version = 'v1';
    var texts = const ['原始代号甲', '用户乙', '原始代号丙'];
    client.onObserve = (_) async => _obs(chatVersion: version);
    client.onChat = (a, c) async => _msgs(texts);

    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            repositoryProvider.overrideWithValue(repo),
            syncCoordinatorProvider.overrideWithValue(coordinator),
            displayRegexProvider.overrideWith((ref) => depthSensitive),
          ],
          child: const MaterialApp(
            home: ReaderPage(avatar: 'alice.png', chat: 'chat1'),
          ),
        ),
      );
      await _pumpUntil(tester, () {
        final state = tester.state(find.byType(ReaderPage)) as dynamic;
        return (state.debugLoadedFloorCount as int) >= 3 &&
            (state.debugRequestKeyComputations as int) >= 3 &&
            find
                .textContaining('公开词甲', findRichText: true)
                .evaluate()
                .isNotEmpty;
      }, reason: '首屏下发并应用 minDepth 1 显示正则');
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      await tester.pump(const Duration(milliseconds: 40));
      expect(
        find.textContaining('原始代号丙', findRichText: true),
        findsWidgets,
        reason: '首屏最新 AI 楼 depth 0 不满足 minDepth 1',
      );
      final keysBefore = state.debugRequestKeyComputations as int;
      final missesBefore = state.debugRenderCacheMisses as int;

      debugResetReaderMessageTileBuilds();
      version = 'v2';
      texts = const ['原始代号甲', '用户乙', '原始代号丙', '用户丁', '原始代号戊'];
      await _pumpUntil(
        tester,
        () => find
            .textContaining('原始代号戊', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '追加两楼后旧 AI 楼进入 minDepth 1',
      );
      expect(
        find.textContaining('公开词丙', findRichText: true),
        findsWidgets,
        reason: '旧第三楼 depth 升为 2 后应免刷新按正则渲染',
      );
      expect(find.textContaining('原始代号丙', findRichText: true), findsNothing);
      expect(debugReaderMessageTileBuilds[2], greaterThan(0));
      expect(
        (state.debugRenderCacheMisses as int) - missesBefore,
        4,
        reason: '深度敏感正则下两楼旧 AI 正文与两楼新增楼层都需重渲染',
      );
      expect(
        (state.debugRequestKeyComputations as int) - keysBefore,
        4,
        reason: '深度敏感正则下旧 AI 楼与新楼都必须重算请求 key',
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

  testWidgets('被另一聊天路由覆盖再返回后自动恢复同步并接收文字与迟到图', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-resume-');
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
    final imageCache = ChatImageCache(
      scope: 'test',
      fetch: client.fetchChatImage,
    );

    var aVersion = 'a1';
    var bVersion = 'b1';
    var aTexts = const ['旧聊天初始'];
    var aShowImage = false;
    var aImageReady = false;
    var chat1SnapshotCalls = 0;
    client.onObserve = (t) async =>
        _obs(chatVersion: t.chat == 'chat1' ? aVersion : bVersion);
    client.onChat = (avatar, chat) async {
      if (chat == 'chat1') {
        chat1SnapshotCalls++;
        return _msgs(
          aTexts,
          imageOn: aShowImage ? 2 : -1,
          imageReady: aImageReady,
        );
      }
      return _msgs(const ['新聊天初始']);
    };
    final navKey = GlobalKey<NavigatorState>();

    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            repositoryProvider.overrideWithValue(repo),
            syncCoordinatorProvider.overrideWithValue(coordinator),
            chatImageCacheProvider.overrideWithValue(imageCache),
          ],
          child: MaterialApp(
            navigatorKey: navKey,
            navigatorObservers: [readerRouteObserver],
            home: const ReaderPage(avatar: 'alice.png', chat: 'chat1'),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('旧聊天初始', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '旧聊天首屏',
      );

      // 真实入口：通知深链/聊天入口会把新的 ReaderPage 压到当前阅读器上面。
      navKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const ReaderPage(avatar: 'alice.png', chat: 'chat2'),
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('新聊天初始', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '新聊天首屏',
      );
      await tester.pump(const Duration(milliseconds: 80));
      final coveredCalls = chat1SnapshotCalls;
      await tester.pump(const Duration(milliseconds: 150));
      expect(chat1SnapshotCalls, coveredCalls, reason: '旧聊天被覆盖时应暂停空闲快照轮询');

      // 旧聊天在后台完成文字，随后图片迟到就绪。
      aVersion = 'a2';
      aTexts = const ['旧聊天初始', '用户触发', '旧聊天自动回复'];
      aShowImage = true;
      aImageReady = true;
      navKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // 返回旧阅读器后不得依赖手动刷新：重新挂接并自动补拉快照。
      await _pumpUntil(
        tester,
        () => find
            .textContaining('旧聊天自动回复', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '返回旧聊天后自动补拉文字',
      );
      await _pumpUntil(
        tester,
        () => find
            .byKey(
              const ValueKey('chat-image-bytes-2-0-/user/images/2026/late.png'),
            )
            .evaluate()
            .isNotEmpty,
        reason: '返回旧聊天后迟到图免刷新渲染',
      );
      expect(client.imageFetches, 1);
      expect(chat1SnapshotCalls, greaterThan(coveredCalls));

      // 恢复后继续自动跟踪：再一次后台更新也能免刷新到达。
      aVersion = 'a3';
      aTexts = const ['旧聊天初始', '用户触发', '旧聊天自动回复', '恢复后继续推送'];
      await _pumpUntil(
        tester,
        () => find
            .textContaining('恢复后继续推送', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '返回后持续自动同步',
      );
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

  testWidgets('草稿延迟加载期间输入，加载完成后自动保存且不覆盖用户输入', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-draft-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    final repo = _DelayedDraftRepository(
      client: client,
      db: db,
      account: 'alice',
    );
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 40),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final imageCache = ChatImageCache(
      scope: 'test',
      fetch: client.fetchChatImage,
    );

    try {
      await tester.runAsync(() => repo.saveDraft('alice.png', 'chat1', '旧草稿'));
      final draftGate = Completer<void>();
      repo.draftGate = draftGate;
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
      final composer = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.hintText == '输入消息…' &&
            w.controller != null,
      );
      await _pumpUntil(
        tester,
        () => composer.evaluate().isNotEmpty,
        reason: '阅读器输入框',
      );
      expect(
        tester.widget<TextField>(composer).controller?.text,
        isEmpty,
        reason: '旧草稿仍在异步读取中',
      );

      // 用户在草稿读取完成前已经输入；迟到的旧草稿不得覆盖，且新输入必须落库。
      await tester.enterText(composer, '加载中输入');
      await tester.pump();
      expect(tester.widget<TextField>(composer).controller?.text, '加载中输入');

      draftGate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        tester.widget<TextField>(composer).controller?.text,
        '加载中输入',
        reason: '迟到的旧草稿不覆盖用户输入',
      );

      await tester.pump(const Duration(milliseconds: 450));
      final saved = await tester.runAsync(
        () => repo.loadDraft('alice.png', 'chat1'),
      );
      expect(saved?.text, '加载中输入', reason: '加载窗口内的输入应在防抖后自动保存');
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

  testWidgets('草稿加载完成前清空输入，迟到的旧草稿不得复活', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-draft-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    final repo = _DelayedDraftRepository(
      client: client,
      db: db,
      account: 'alice',
    );
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 40),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final imageCache = ChatImageCache(
      scope: 'test',
      fetch: client.fetchChatImage,
    );

    try {
      await tester.runAsync(() => repo.saveDraft('alice.png', 'chat1', '旧草稿'));
      final draftGate = Completer<void>();
      repo.draftGate = draftGate;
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
      final composer = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.hintText == '输入消息…' &&
            w.controller != null,
      );
      await _pumpUntil(
        tester,
        () => composer.evaluate().isNotEmpty,
        reason: '阅读器输入框',
      );
      expect(
        tester.widget<TextField>(composer).controller?.text,
        isEmpty,
        reason: '旧草稿仍在异步读取中',
      );

      // 用户在读取完成前输入又删除：不能因为读到空输入而把旧草稿写回来。
      await tester.enterText(composer, '临时修改');
      await tester.pump();
      await tester.enterText(composer, '');
      await tester.pump();

      draftGate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        tester.widget<TextField>(composer).controller?.text,
        isEmpty,
        reason: '加载窗口内已清空输入，迟到的旧草稿不得回填',
      );

      await tester.pump(const Duration(milliseconds: 450));
      final saved = await tester.runAsync(
        () => repo.loadDraft('alice.png', 'chat1'),
      );
      expect(saved, isNull, reason: '加载窗口内清空草稿后应在防抖后删除旧草稿');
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

  testWidgets('草稿读取挂起时清空输入并退出，旧草稿必须删除', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-draft-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    final repo = _DelayedDraftRepository(
      client: client,
      db: db,
      account: 'alice',
    );
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 40),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final imageCache = ChatImageCache(
      scope: 'test',
      fetch: client.fetchChatImage,
    );

    try {
      await tester.runAsync(() => repo.saveDraft('alice.png', 'chat1', '旧草稿'));
      final draftGate = Completer<void>();
      repo.draftGate = draftGate;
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
      final composer = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.hintText == '输入消息…' &&
            w.controller != null,
      );
      await _pumpUntil(
        tester,
        () => composer.evaluate().isNotEmpty,
        reason: '阅读器输入框',
      );

      // 读取挂起时输入又清空，还没等到读取返回就退出阅读器。
      await tester.enterText(composer, '临时修改');
      await tester.pump();
      await tester.enterText(composer, '');
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 500));
      draftGate.complete();
      await tester.pump();

      final saved = await tester.runAsync(
        () => repo.loadDraft('alice.png', 'chat1'),
      );
      expect(saved, isNull, reason: '读取挂起时清空并退出，旧草稿不能在退出时被回写');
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

  testWidgets('协调器切换前未到防抖的新草稿写入旧仓库且不串到新账号', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-draft-switch-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final clientA = _FakeClient();
    final clientB = _FakeClient();
    final repoA = StRepository(client: clientA, db: db, account: 'alice');
    final repoB = StRepository(client: clientB, db: db, account: 'bob');
    final coordinatorA = SyncCoordinator(
      repo: repoA,
      idleInterval: const Duration(milliseconds: 40),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final coordinatorB = SyncCoordinator(
      repo: repoB,
      idleInterval: const Duration(milliseconds: 40),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final imageCache = ChatImageCache(
      scope: 'test',
      fetch: clientA.fetchChatImage,
    );
    final container = ProviderContainer(
      overrides: [
        repositoryProvider.overrideWith(
          (ref) => ref.watch(_activeRepoProvider),
        ),
        syncCoordinatorProvider.overrideWith(
          (ref) => ref.watch(_activeCoordinatorProvider),
        ),
        chatImageCacheProvider.overrideWithValue(imageCache),
      ],
    );
    container.read(_activeRepoProvider.notifier).select(repoA);
    container.read(_activeCoordinatorProvider.notifier).select(coordinatorA);

    try {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: ReaderPage(avatar: 'alice.png', chat: 'chat1'),
          ),
        ),
      );
      final composer = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.hintText == '输入消息…' &&
            w.controller != null,
      );
      await _pumpUntil(
        tester,
        () => composer.evaluate().isNotEmpty,
        reason: '阅读器输入框',
      );
      await tester.pump(const Duration(milliseconds: 150));

      await tester.enterText(composer, '切换前草稿');
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        await tester.runAsync(() => repoA.loadDraft('alice.png', 'chat1')),
        isNull,
        reason: '防抖尚未到期，旧仓库还没有落库',
      );

      container.read(_activeRepoProvider.notifier).select(repoB);
      container.read(_activeCoordinatorProvider.notifier).select(coordinatorB);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      final saved = await tester.runAsync(
        () => repoA.loadDraft('alice.png', 'chat1'),
      );
      expect(saved?.text, '切换前草稿', reason: '切换账号/协调器前应保存旧仓库待落库草稿');
      final leaked = await tester.runAsync(
        () => repoB.loadDraft('alice.png', 'chat1'),
      );
      expect(leaked, isNull, reason: '旧账号草稿不得写入新账号仓库');
      expect(
        tester.widget<TextField>(composer).controller?.text,
        isEmpty,
        reason: '新账号输入框保持隔离',
      );
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinatorA.dispose();
      coordinatorB.dispose();
      imageCache.dispose();
      clientA.close();
      clientB.close();
      container.dispose();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('清空已加载草稿后立即切换，旧仓库草稿在切换前删除', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-draft-clear-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final clientA = _FakeClient();
    final clientB = _FakeClient();
    final repoA = StRepository(client: clientA, db: db, account: 'alice');
    final repoB = StRepository(client: clientB, db: db, account: 'bob');
    final coordinatorA = SyncCoordinator(
      repo: repoA,
      idleInterval: const Duration(milliseconds: 40),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final coordinatorB = SyncCoordinator(
      repo: repoB,
      idleInterval: const Duration(milliseconds: 40),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final imageCache = ChatImageCache(
      scope: 'test',
      fetch: clientA.fetchChatImage,
    );
    final container = ProviderContainer(
      overrides: [
        repositoryProvider.overrideWith(
          (ref) => ref.watch(_activeRepoProvider),
        ),
        syncCoordinatorProvider.overrideWith(
          (ref) => ref.watch(_activeCoordinatorProvider),
        ),
        chatImageCacheProvider.overrideWithValue(imageCache),
      ],
    );
    container.read(_activeRepoProvider.notifier).select(repoA);
    container.read(_activeCoordinatorProvider.notifier).select(coordinatorA);

    try {
      await tester.runAsync(() => repoA.saveDraft('alice.png', 'chat1', '旧草稿'));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: ReaderPage(avatar: 'alice.png', chat: 'chat1'),
          ),
        ),
      );
      final composer = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.hintText == '输入消息…' &&
            w.controller != null,
      );
      await _pumpUntil(
        tester,
        () =>
            composer.evaluate().isNotEmpty &&
            tester.widget<TextField>(composer).controller?.text == '旧草稿',
        reason: '旧草稿已载入',
      );

      await tester.enterText(composer, '');
      await tester.pump(const Duration(milliseconds: 50));
      final before = await tester.runAsync(
        () => repoA.loadDraft('alice.png', 'chat1'),
      );
      expect(before?.text, '旧草稿', reason: '删除防抖尚未到期');

      container.read(_activeRepoProvider.notifier).select(repoB);
      container.read(_activeCoordinatorProvider.notifier).select(coordinatorB);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      final after = await tester.runAsync(
        () => repoA.loadDraft('alice.png', 'chat1'),
      );
      expect(after, isNull, reason: '清空后立即切换也必须在旧仓库落盘删除');
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinatorA.dispose();
      coordinatorB.dispose();
      imageCache.dispose();
      clientA.close();
      clientB.close();
      container.dispose();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('入队超时保留输入与草稿，确认接单后才清空且不会重复发送', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-send-');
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
    final imageCache = ChatImageCache(
      scope: 'test',
      fetch: client.fetchChatImage,
    );

    var jobVisible = false;
    String? jobId;
    var version = 'v1';
    var texts = const ['初始文字'];
    var holdObserve = false;
    final releaseObserve = Completer<void>();

    client.onObserve = (t) async {
      if (holdObserve) await releaseObserve.future;
      return _obs(
        chatVersion: version,
        jobs: [
          if (jobVisible && jobId != null)
            _job(jobId!, RemoteJobStates.queued, updated: 2),
        ],
      );
    };
    client.onChat = (a, c) async => _msgs(texts);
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
          holdObserve = true;
          throw StException(StChannel.network, 'TIMEOUT');
        };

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
      final composer = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.hintText == '输入消息…' &&
            w.controller != null,
      );
      await _pumpUntil(
        tester,
        () =>
            find
                .textContaining('初始文字', findRichText: true)
                .evaluate()
                .isNotEmpty &&
            composer.evaluate().isNotEmpty,
        reason: '首屏快照与输入框',
      );

      await tester.enterText(composer, '超时也要留住');
      await tester.pump(const Duration(milliseconds: 450));
      final savedDraft = await tester.runAsync(
        () => repo.loadDraft('alice.png', 'chat1'),
      );
      expect(savedDraft?.text, '超时也要留住');

      // 电脑已就绪但入队响应丢失：仓库落 unconfirmed，界面不得当成已发送。
      await tester.tap(find.byTooltip('发送'));
      await _pumpUntil(
        tester,
        () => find.textContaining('没拿到回执').evaluate().isNotEmpty,
        reason: '显示未确认回执状态',
      );
      expect(client.enqueueCalls, 1);
      expect(
        tester.widget<TextField>(composer).controller?.text,
        '超时也要留住',
        reason: '没拿到回执时输入框不能被清空',
      );
      final keptDraft = await tester.runAsync(
        () => repo.loadDraft('alice.png', 'chat1'),
      );
      expect(keptDraft?.text, '超时也要留住', reason: '未确认不能删除持久化草稿');
      final pending = (await tester.runAsync(
        () => repo.listPendingForTarget('alice.png', 'chat1'),
      ))!;
      expect(pending, hasLength(1));
      expect(pending.single.state, PendingRequestState.unconfirmed);
      expect(pending.single.text, '超时也要留住');

      // 核对完成前再次点击也不能重复入队。
      await tester.tap(find.byTooltip('发送'));
      await tester.pump(const Duration(milliseconds: 60));
      expect(client.enqueueCalls, 1);
      expect(find.textContaining('上一条请求还没有确认结果'), findsOneWidget);

      // 电脑随后以同一 requestId 上报任务：确认接单后才清空未改动的输入与草稿。
      jobVisible = true;
      version = 'v2';
      texts = const ['初始文字', '超时也要留住'];
      holdObserve = false;
      releaseObserve.complete();
      await _pumpUntil(
        tester,
        () =>
            find
                .textContaining('排队中', findRichText: true)
                .evaluate()
                .isNotEmpty &&
            tester.widget<TextField>(composer).controller?.text.isEmpty == true,
        reason: '确认接单后清理输入',
      );
      final clearedDraft = await tester.runAsync(
        () => repo.loadDraft('alice.png', 'chat1'),
      );
      expect(clearedDraft, isNull);
    } finally {
      if (!releaseObserve.isCompleted) releaseObserve.complete();
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      imageCache.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('无法自动化核对的旧请求继续阻断发送，人工解除后保留新草稿且可正常发送', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-unknown-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(hours: 1),
      backgroundInterval: const Duration(hours: 1),
      queuePollInterval: const Duration(hours: 1),
      repliedPollInterval: const Duration(hours: 1),
    );
    final imageCache = ChatImageCache(
      scope: 'test',
      fetch: client.fetchChatImage,
    );
    const target = RemoteTarget(avatar: 'alice.png', chat: 'chat1');
    client.onRecovery = ({
      required target,
      required epoch,
      required requestId,
    }) async => _job(requestId, RemoteJobStates.queued);
    final legacy = PendingRequest(
      requestId: 'req-legacy',
      target: target,
      action: RemoteActions.send,
      epoch: 'ep-1',
      state: PendingRequestState.unknown,
      text: '电脑可能已经收到',
      error: 'RECOVERY_UNSUPPORTED',
      account: 'alice',
      serverVersion: '0.1.22',
      createdAt: 1,
      updatedAt: 2,
    );
    try {
      await tester.runAsync(
        () => db.savePending(repo.baseUrl, 'alice', legacy),
      );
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
      final composer = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.hintText == '输入消息…' &&
            w.controller != null,
      );
      await _pumpUntil(
        tester,
        () =>
            find.textContaining('默认').evaluate().isNotEmpty &&
            composer.evaluate().isNotEmpty &&
            find.textContaining('无法确认').evaluate().isNotEmpty,
        reason: '旧请求被加载并显示待人工核对',
      );
      // 旧请求为 unknown 时仍挡住新发送，不额外发起 observe 或 enqueue。
      await _pumpUntil(
        tester,
        () => client.observeCalls > 0,
        reason: '阅读器首次自动对账',
      );
      final observesBefore = client.observeCalls;
      await tester.enterText(composer, '人工解除后继续输入');
      await tester.tap(find.byTooltip('发送'));
      await _pumpUntil(
        tester,
        () => find.textContaining('上一条请求还没有确认结果').evaluate().isNotEmpty,
        reason: 'unknown 仍提示上一条未确认',
      );
      expect(client.observeCalls, observesBefore);
      expect(client.enqueueCalls, 0);
      expect(tester.widget<TextField>(composer).controller?.text, '人工解除后继续输入');

      // 电脑页已把解除结果持久化为 acknowledged，并通知读者清掉提示。
      final acknowledged = legacy.copyWith(
        state: PendingRequestState.acknowledged,
        updatedAt: 3,
      );
      await tester.runAsync(
        () => db.savePending(repo.baseUrl, 'alice', acknowledged),
      );
      coordinator.trackPending(acknowledged);
      await _pumpUntil(
        tester,
        () => find.textContaining('无法确认').evaluate().isEmpty,
        reason: '人工解除后清空旧提示',
      );
      await tester.tap(find.byTooltip('发送'));
      await _pumpUntil(
        tester,
        () => client.enqueueCalls == 1,
        reason: '人工解除后新发送进入入队',
      );
      await tester.pump(const Duration(milliseconds: 60));
      expect(client.enqueueCalls, 1);
      final rows = await tester.runAsync(
        () => repo.listPendingForTarget(target.avatar, target.chat),
      );
      expect(rows, hasLength(2));
      final oldRow = rows!.singleWhere((r) => r.requestId == 'req-legacy');
      expect(oldRow.state, PendingRequestState.acknowledged);
      final newRow = rows.singleWhere((r) => r.requestId != 'req-legacy');
      expect(newRow.state, PendingRequestState.sent);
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

  testWidgets('入队超时后用户继续修改，确认接单不得清掉新输入与新草稿', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-reader-send-edit-',
    );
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
    final imageCache = ChatImageCache(
      scope: 'test',
      fetch: client.fetchChatImage,
    );

    var jobVisible = false;
    String? jobId;
    var version = 'v1';
    var texts = const ['初始文字'];
    var holdObserve = false;
    final releaseObserve = Completer<void>();

    client.onObserve = (t) async {
      if (holdObserve) await releaseObserve.future;
      return _obs(
        chatVersion: version,
        jobs: [
          if (jobVisible && jobId != null)
            _job(jobId!, RemoteJobStates.queued, updated: 2),
        ],
      );
    };
    client.onChat = (a, c) async => _msgs(texts);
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
          holdObserve = true;
          throw StException(StChannel.network, 'TIMEOUT');
        };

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
      final composer = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.hintText == '输入消息…' &&
            w.controller != null,
      );
      await _pumpUntil(
        tester,
        () =>
            find
                .textContaining('初始文字', findRichText: true)
                .evaluate()
                .isNotEmpty &&
            composer.evaluate().isNotEmpty,
        reason: '首屏快照与输入框',
      );

      await tester.enterText(composer, '原始超时文本');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.tap(find.byTooltip('发送'));
      await _pumpUntil(
        tester,
        () => find.textContaining('没拿到回执').evaluate().isNotEmpty,
        reason: '显示未确认回执状态',
      );
      expect(tester.widget<TextField>(composer).controller?.text, '原始超时文本');

      // 等待核对期间用户继续输入下一条草稿；新内容不能被旧请求的回执覆盖。
      await tester.enterText(composer, '用户改过的新草稿');
      await tester.pump(const Duration(milliseconds: 450));
      final editedDraft = await tester.runAsync(
        () => repo.loadDraft('alice.png', 'chat1'),
      );
      expect(editedDraft?.text, '用户改过的新草稿');

      jobVisible = true;
      version = 'v2';
      texts = const ['初始文字', '原始超时文本'];
      holdObserve = false;
      releaseObserve.complete();
      await _pumpUntil(
        tester,
        () => find
            .textContaining('发送：排队中', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '确认原请求已接单',
      );
      expect(
        tester.widget<TextField>(composer).controller?.text,
        '用户改过的新草稿',
        reason: '确认接单不能清空用户新输入',
      );
      final stillEdited = await tester.runAsync(
        () => repo.loadDraft('alice.png', 'chat1'),
      );
      expect(stillEdited?.text, '用户改过的新草稿', reason: '新草稿不能被旧回执删除');
    } finally {
      if (!releaseObserve.isCompleted) releaseObserve.complete();
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      imageCache.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('阅读器真实搜索入口的摘要不切断 ZWJ 表情字素簇', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-search-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    final family = '👨‍👩‍👧';
    final body = '$family${'b' * 17}KEY';
    client.onChat = (a, c) async => _msgs(['初始文字', body]);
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
            .textContaining('初始文字', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏快照',
      );
      await tester.tap(find.byTooltip('搜索消息'));
      await tester.pump();
      final searchBox = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '搜索消息…',
      );
      expect(searchBox, findsOneWidget);
      await tester.enterText(searchBox, 'KEY');
      await tester.pump();

      // 命中在家庭表情后：摘要从完整字簇之后开始，不能留下孤立 ZWJ/半个表情。
      expect(find.text('…${'b' * 17}KEY', findRichText: true), findsOneWidget);
      final richTexts = tester
          .widgetList<RichText>(find.byType(RichText))
          .map((w) => w.text.toPlainText());
      expect(richTexts.where((t) => t.contains('\u200d')), isEmpty);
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

  testWidgets('搜索只命中当前显示正文，不暴露思考脚本和缺失楼示例', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-reader-search-projection-',
    );
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    ChatMessage ai(int i, String mes) => ChatMessage(
      index: i,
      name: 'Alice',
      isUser: false,
      sendDate: '2026-12-25 10:00:0$i',
      mes: mes,
      swipeId: 0,
      swipes: [mes],
    );
    client.onChat = (a, c) async => [
      ai(0, '<think>隐藏思考里的秘密词</think><content>可见正文 KEY</content>'),
      ai(1, '<content>前<script>脚本里的秘密词</script>后文 KEY</content>'),
      ai(2, '示例 `<content>伪正文示例</content>`'),
      ChatMessage(
        index: 3,
        name: 'You',
        isUser: true,
        sendDate: '2026-12-25 10:00:03',
        mes: '用户可见 KEY',
        swipeId: 0,
        swipes: const ['用户可见 KEY'],
      ),
    ];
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
            .textContaining('可见正文 KEY', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏正文',
      );
      await tester.tap(find.byTooltip('搜索消息'));
      await tester.pump();
      final searchBox = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '搜索消息…',
      );
      expect(searchBox, findsOneWidget);

      for (final hidden in ['隐藏思考里的秘密词', '脚本里的秘密词', '伪正文示例']) {
        await tester.enterText(searchBox, hidden);
        await tester.pump();
        expect(
          find.text('本地快照里没有找到这个词'),
          findsOneWidget,
          reason: '隐藏内容 "$hidden" 不能出现在搜索结果',
        );
        final hiddenSnippets = tester
            .widgetList<RichText>(
              find.descendant(
                of: find.byType(ListTile),
                matching: find.byType(RichText),
              ),
            )
            .map((w) => w.text.toPlainText())
            .toList();
        expect(
          hiddenSnippets.where((t) => t.contains(hidden)),
          isEmpty,
          reason: '隐藏内容 "$hidden" 不能出现在摘要',
        );
      }

      await tester.enterText(searchBox, 'KEY');
      await tester.pump();
      expect(find.text('本地快照里没有找到这个词'), findsNothing);
      expect(find.text('#1'), findsOneWidget);
      expect(find.text('#2'), findsOneWidget);
      expect(find.text('#3'), findsNothing);
      expect(find.text('#4'), findsOneWidget);
      final snippets = tester
          .widgetList<RichText>(
            find.descendant(
              of: find.byType(ListTile),
              matching: find.byType(RichText),
            ),
          )
          .map((w) => w.text.toPlainText())
          .toList();
      expect(snippets.any((t) => t.contains('可见正文 KEY')), isTrue);
      expect(snippets.any((t) => t.contains('用户可见 KEY')), isTrue);
      expect(
        snippets.where((t) => t.contains('<think>') || t.contains('<script>')),
        isEmpty,
      );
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

  testWidgets('搜索命中显示正则新增词，正则更新后失效旧摘要', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-reader-search-regex-',
    );
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    client.onChat = (a, c) async => _msgs(['原始代号 尾巴']);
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
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            repositoryProvider.overrideWithValue(repo),
            syncCoordinatorProvider.overrideWithValue(coordinator),
            chatImageCacheProvider.overrideWithValue(imageCache),
            displayRegexProvider.overrideWith(
              (ref) => ref.watch(_searchRegexProvider),
            ),
          ],
          child: const MaterialApp(
            home: ReaderPage(avatar: 'alice.png', chat: 'chat1'),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('公开词 尾巴', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '显示正则改写后的首屏正文',
      );
      await tester.tap(find.byTooltip('搜索消息'));
      await tester.pump();
      final searchBox = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '搜索消息…',
      );
      expect(searchBox, findsOneWidget);

      await tester.enterText(searchBox, '公开词');
      await tester.pump();
      expect(find.text('本地快照里没有找到这个词'), findsNothing);
      expect(find.text('#1'), findsOneWidget);
      expect(find.textContaining('公开词 尾巴', findRichText: true), findsWidgets);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(ReaderPage)),
      );
      container.read(_searchRegexProvider.notifier).rename('更新词');
      await _pumpUntil(
        tester,
        () => find.text('本地快照里没有找到这个词').evaluate().isNotEmpty,
        reason: '正则更新后旧的“公开词”命中与摘要必须失效',
      );
      await tester.enterText(searchBox, '更新词');
      await tester.pump();
      expect(find.text('#1'), findsOneWidget);
      expect(find.textContaining('更新词 尾巴', findRichText: true), findsWidgets);
      expect(find.textContaining('公开词', findRichText: true), findsNothing);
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

  testWidgets('真实搜索入口按查询空白匹配显示正文中的连续空白', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-reader-search-whitespace-',
    );
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    client.onChat = (a, c) async => _msgs(['原始代号']);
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
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            repositoryProvider.overrideWithValue(repo),
            syncCoordinatorProvider.overrideWithValue(coordinator),
            chatImageCacheProvider.overrideWithValue(imageCache),
            displayRegexProvider.overrideWith(
              (ref) => _searchRenameRule('公开词   尾巴'),
            ),
          ],
          child: const MaterialApp(
            home: ReaderPage(avatar: 'alice.png', chat: 'chat1'),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('公开词   尾巴', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '显示正则改写后带连续空白的首屏正文',
      );
      await tester.tap(find.byTooltip('搜索消息'));
      await tester.pump();
      final searchBox = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '搜索消息…',
      );
      expect(searchBox, findsOneWidget);

      await tester.enterText(searchBox, '公开词 尾巴');
      await tester.pump();
      expect(find.text('本地快照里没有找到这个词'), findsNothing);
      expect(find.text('#1'), findsOneWidget);
      expect(find.textContaining('公开词   尾巴', findRichText: true), findsWidgets);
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
