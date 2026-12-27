import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/core/session_store.dart';
import 'package:st_go/core/sync_coordinator.dart';
import 'package:st_go/features/reader/chat_image.dart';
import 'package:st_go/features/reader/reader_page.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

final Uint8List _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

class _ImmersiveSwitchableSession extends SessionNotifier {
  void setSession(SessionState next) => state = next;
}

final _immersiveActiveRepoProvider =
    NotifierProvider<_ImmersiveActiveRepoNotifier, StRepository?>(
      _ImmersiveActiveRepoNotifier.new,
    );

class _ImmersiveActiveRepoNotifier extends Notifier<StRepository?> {
  @override
  StRepository? build() => null;

  void select(StRepository? repo) => state = repo;
}

final _immersiveActiveCoordinatorProvider =
    NotifierProvider<_ImmersiveActiveCoordinatorNotifier, SyncCoordinator?>(
      _ImmersiveActiveCoordinatorNotifier.new,
    );

class _ImmersiveActiveCoordinatorNotifier extends Notifier<SyncCoordinator?> {
  @override
  SyncCoordinator? build() => null;

  void select(SyncCoordinator? coordinator) => state = coordinator;
}

class _ImmersiveFakeClient extends SillyTavernClient {
  _ImmersiveFakeClient(this.messages) : super(baseUrl: 'https://st.test');

  final List<ChatMessage> messages;
  int enqueueCalls = 0;
  String? enqueuedText;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async =>
      const RemoteObserve(
        epoch: 'ep-1',
        serverVersion: '0.1.22',
        online: true,
        workerPresence: 'fresh',
        ready: true,
        tagProtocol: 2,
        tagStatus: 'ready',
        chatVersion: 'v1',
      );

  @override
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) async => messages;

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
    enqueuedText = text;
    return RemoteJob(
      id: requestId,
      action: action,
      state: RemoteJobStates.queued,
      created: 1,
      updated: 1,
    );
  }

  @override
  Future<Uint8List?> fetchChatImage(
    String path, {
    ChatImageRequest? request,
  }) async => _pngBytes;
}

List<ChatMessage> _messages({int count = 24, int imageOn = -1}) => [
  for (var i = 0; i < count; i++)
    () {
      final text = '第 $i 楼 正文。${'这是沉浸阅读测试用的长段落文字。' * 8}';
      final withImage = i == imageOn;
      const prompt = '<bbi_image prompt="猫">HIDDEN_PROMPT</bbi_image>';
      final body = withImage ? '$text$prompt' : text;
      final mes = i.isEven ? '<content>$body</content>' : body;
      return ChatMessage(
        index: i,
        name: i.isEven ? 'Alice' : 'You',
        isUser: i.isOdd,
        sendDate: '2026-12-25 10:00:${i.toString().padLeft(2, '0')}',
        mes: mes,
        swipeId: 0,
        swipes: [mes],
        raw: {
          'name': i.isEven ? 'Alice' : 'You',
          'is_user': i.isOdd,
          'send_date': '2026-12-25 10:00:${i.toString().padLeft(2, '0')}',
          'mes': mes,
          'swipe_id': 0,
          'swipes': [mes],
          if (withImage)
            'extra': {
              'bbiImage': {
                '0': {
                  '猫': [
                    {
                      'status': 'ready',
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

List<ChatMessage> _bobMessages({int count = 24}) => [
  for (var i = 0; i < count; i++)
    () {
      final text = 'B账号 第 $i 楼 正文。${'这是新账号的合成聊天文字。' * 8}';
      final mes = '<content>$text</content>';
      return ChatMessage(
        index: i,
        name: 'BobCharacter',
        isUser: false,
        sendDate: '2026-12-25 11:00:${i.toString().padLeft(2, '0')}',
        mes: mes,
        swipeId: 0,
        swipes: [mes],
        raw: {
          'name': 'BobCharacter',
          'is_user': false,
          'send_date': '2026-12-25 11:00:${i.toString().padLeft(2, '0')}',
          'mes': mes,
          'swipe_id': 0,
          'swipes': [mes],
        },
      );
    }(),
];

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

Future<void> _runWithReader(
  WidgetTester tester,
  Future<void> Function({
    required _ImmersiveFakeClient client,
    required double textScale,
  })
  body, {
  required double textScale,
  Size size = const Size(320, 640),
  double keyboardInset = 0,
  ThemeMode themeMode = ThemeMode.light,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  databaseFactory = databaseFactoryFfiNoIsolate;
  final tempDir = Directory.systemTemp.createTempSync('stgo-immersive-');
  late AppDb db;
  await tester.runAsync(() async {
    db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
  });
  final client = _ImmersiveFakeClient(_messages(imageOn: 23));
  final repo = StRepository(client: client, db: db, account: 'alice');
  final coordinator = SyncCoordinator(
    repo: repo,
    idleInterval: const Duration(milliseconds: 25),
    backgroundInterval: const Duration(milliseconds: 20),
    queuePollInterval: const Duration(milliseconds: 15),
    repliedPollInterval: const Duration(milliseconds: 15),
  );
  final imageCache = ChatImageCache(
    scope: 'immersive-test',
    fetch: client.fetchChatImage,
  );
  try {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDbProvider.overrideWithValue(db),
          repositoryProvider.overrideWithValue(repo),
          syncCoordinatorProvider.overrideWithValue(coordinator),
          chatImageCacheProvider.overrideWithValue(imageCache),
          initialSessionProvider.overrideWithValue(
            const StoredSession(
              baseUrl: 'https://st.test',
              handle: 'alice',
              client: {'baseUrl': 'https://st.test'},
            ),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(brightness: Brightness.light),
          darkTheme: ThemeData(brightness: Brightness.dark),
          themeMode: themeMode,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
              viewInsets: keyboardInset == 0
                  ? null
                  : EdgeInsets.only(bottom: keyboardInset),
            ),
            child: child!,
          ),
          home: const ReaderPage(avatar: 'alice.png', chat: 'chat1'),
        ),
      ),
    );
    await _pumpUntil(
      tester,
      () => find
          .textContaining('第 0 楼 正文', findRichText: true)
          .evaluate()
          .isNotEmpty,
      reason: '首屏正文',
    );
    await body(client: client, textScale: textScale);
  } finally {
    imageCache.dispose();
    coordinator.dispose();
    await db.close();
    tempDir.deleteSync(recursive: true);
  }
}

Future<void> _runImmersiveAccountSwitchScenario(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  databaseFactory = databaseFactoryFfiNoIsolate;

  final tempDir = Directory.systemTemp.createTempSync('stgo-immersive-acct-');
  late AppDb db;
  await tester.runAsync(() async {
    db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
  });
  final aliceMessages = _messages(imageOn: -1);
  final bobMessages = _bobMessages();
  final clientA = _ImmersiveFakeClient(aliceMessages);
  final clientB = _ImmersiveFakeClient(bobMessages);
  final repoA = StRepository(client: clientA, db: db, account: 'alice');
  final repoB = StRepository(client: clientB, db: db, account: 'bob');
  final coordinatorA = SyncCoordinator(
    repo: repoA,
    idleInterval: const Duration(milliseconds: 25),
    backgroundInterval: const Duration(milliseconds: 20),
    queuePollInterval: const Duration(milliseconds: 15),
    repliedPollInterval: const Duration(milliseconds: 15),
  );
  final coordinatorB = SyncCoordinator(
    repo: repoB,
    idleInterval: const Duration(milliseconds: 25),
    backgroundInterval: const Duration(milliseconds: 20),
    queuePollInterval: const Duration(milliseconds: 15),
    repliedPollInterval: const Duration(milliseconds: 15),
  );
  final imageCache = ChatImageCache(
    scope: 'immersive-acct-test',
    fetch: clientA.fetchChatImage,
  );
  final container = ProviderContainer(
    overrides: [
      appDbProvider.overrideWithValue(db),
      initialSessionProvider.overrideWithValue(
        const StoredSession(
          baseUrl: 'https://st.test',
          handle: 'alice',
          client: {'baseUrl': 'https://st.test'},
        ),
      ),
      sessionProvider.overrideWith(_ImmersiveSwitchableSession.new),
      repositoryProvider.overrideWith(
        (ref) => ref.watch(_immersiveActiveRepoProvider),
      ),
      syncCoordinatorProvider.overrideWith(
        (ref) => ref.watch(_immersiveActiveCoordinatorProvider),
      ),
      chatImageCacheProvider.overrideWithValue(imageCache),
    ],
  );
  container.read(_immersiveActiveRepoProvider.notifier).select(repoA);
  container
      .read(_immersiveActiveCoordinatorProvider.notifier)
      .select(coordinatorA);
  final sessionClientB = SillyTavernClient(baseUrl: 'https://st.test');

  try {
    await tester.runAsync(() async {
      await db.saveSnapshot(
        repoA.baseUrl,
        'alice',
        'alice.png',
        'chat1',
        aliceMessages,
      );
      await db.saveSnapshot(
        repoB.baseUrl,
        'bob',
        'alice.png',
        'chat1',
        bobMessages,
      );
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(brightness: Brightness.light),
          home: const ReaderPage(avatar: 'alice.png', chat: 'chat1'),
        ),
      ),
    );
    await _pumpUntil(
      tester,
      () => find
          .textContaining('第 0 楼 正文', findRichText: true)
          .evaluate()
          .isNotEmpty,
      reason: 'alice 正文',
    );
    await tester.tap(find.byTooltip('进入沉浸阅读'));
    await tester.pumpAndSettle();
    expect(find.byType(AppBar), findsNothing);
    await tester.tap(find.byTooltip('输入消息'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
      reason: 'alice 展开沉浸输入后应聚焦',
    );

    (container.read(sessionProvider.notifier) as _ImmersiveSwitchableSession)
        .setSession(
          SessionState(
            client: sessionClientB,
            baseUrl: 'https://st.test',
            handle: 'bob',
          ),
        );
    container.read(_immersiveActiveRepoProvider.notifier).select(repoB);
    container
        .read(_immersiveActiveCoordinatorProvider.notifier)
        .select(coordinatorB);
    await tester.pump();
    await _pumpUntil(
      tester,
      () => find
          .textContaining('B账号 第 0 楼 正文', findRichText: true)
          .evaluate()
          .isNotEmpty,
      reason: 'bob 缓存正文',
    );

    expect(
      find.byType(AppBar),
      findsOneWidget,
      reason: '切换账号后不能继承上一账号的沉浸头部隐藏状态',
    );
    expect(find.byTooltip('进入沉浸阅读'), findsOneWidget);
    expect(find.byTooltip('退出沉浸阅读'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isFalse,
      reason: '切换账号必须释放上一账号的输入焦点',
    );
    expect(
      find.textContaining('这是沉浸阅读测试用的长段落文字', findRichText: true),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  } finally {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    container.dispose();
    coordinatorA.dispose();
    coordinatorB.dispose();
    imageCache.dispose();
    sessionClientB.close();
    clientA.close();
    clientB.close();
    await tester.runAsync(() => db.close());
    tempDir.deleteSync(recursive: true);
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  testWidgets('320dp/2倍字号沉浸阅读：隐藏头部与常驻输入栏、单手入口可达、图片/标签/楼层不丢', (tester) async {
    await _runWithReader(tester, ({required client, required textScale}) async {
      expect(find.byType(AppBar), findsOneWidget);
      final normalListHeight = tester
          .getSize(find.byType(ScrollablePositionedList))
          .height;
      expect(find.byTooltip('进入沉浸阅读'), findsOneWidget);

      await tester.tap(find.byTooltip('进入沉浸阅读'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '进入沉浸阅读后 320dp/2x 不应溢出');
      expect(find.byType(AppBar), findsNothing);
      expect(find.byType(TextField), findsNothing);
      for (final tip in ['输入消息', '跳转到楼层', '回到最新', '正文标签', '退出沉浸阅读']) {
        expect(find.byTooltip(tip), findsOneWidget, reason: '沉浸栏缺少 $tip');
      }
      expect(find.byTooltip('书签'), findsNothing);
      expect(find.byTooltip('刷新'), findsNothing);
      final immersiveListHeight = tester
          .getSize(find.byType(ScrollablePositionedList))
          .height;
      expect(
        immersiveListHeight,
        greaterThan(normalListHeight + 30),
        reason: '收起头部和常驻输入栏应显著增大正文视口',
      );

      await tester.tap(find.byTooltip('跳转到楼层'));
      await tester.pumpAndSettle();
      expect(find.text('跳转到楼层'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('jump-floor-input')),
        '2',
      );
      await tester.tap(find.byKey(const ValueKey('jump-floor-confirm')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('reader-floor-1')), findsOneWidget);

      await tester.tap(find.byTooltip('正文标签'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('标签名'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('回到最新'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('reader-floor-23')), findsOneWidget);
      await _pumpUntil(
        tester,
        () => find
            .byKey(
              const ValueKey(
                'chat-image-bytes-23-0-/user/images/2026/late.png',
              ),
            )
            .evaluate()
            .isNotEmpty,
        reason: '沉浸阅读中配图仍渲染',
      );

      await tester.tap(find.byTooltip('退出沉浸阅读'));
      await tester.pumpAndSettle();
      expect(find.byType(AppBar), findsOneWidget);
      expect(find.byTooltip('进入沉浸阅读'), findsOneWidget);
      expect(find.byTooltip('书签'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, textScale: 2.0);
  });

  testWidgets('沉浸输入按需展开并发送，收起回到紧凑栏；系统返回先退出沉浸而非关闭页面', (tester) async {
    await _runWithReader(tester, ({required client, required textScale}) async {
      await tester.tap(find.byTooltip('进入沉浸阅读'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);

      await tester.tap(find.byTooltip('输入消息'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(find.byTooltip('收起输入栏'), findsOneWidget);
      expect(find.byTooltip('发送'), findsOneWidget);
      expect(find.byTooltip('输入消息'), findsNothing);
      expect(tester.takeException(), isNull);
      final focused = FocusManager.instance.primaryFocus;
      expect(focused, isNotNull, reason: '展开沉浸输入后应聚焦输入框');

      await tester.enterText(find.byType(TextField), '沉浸测试消息');
      await tester.tap(find.byTooltip('发送'));
      await _pumpUntil(
        tester,
        () => client.enqueueCalls == 1,
        reason: '发送消息入队',
      );
      await tester.pumpAndSettle();
      expect(client.enqueuedText, '沉浸测试消息');
      expect(find.byTooltip('发送'), findsOneWidget);

      await tester.tap(find.byTooltip('收起输入栏'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.byTooltip('输入消息'), findsOneWidget);
      expect(find.byTooltip('退出沉浸阅读'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ReaderPage), findsOneWidget);
      expect(find.byType(AppBar), findsOneWidget);
      expect(find.byTooltip('进入沉浸阅读'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, textScale: 1.0);
  });

  testWidgets('390dp 深色大字号与底部键盘：沉浸输入不溢出且发送仍单手可达', (tester) async {
    await _runWithReader(
      tester,
      ({required client, required textScale}) async {
        final context = tester.element(find.byType(ReaderPage));
        expect(Theme.of(context).brightness, Brightness.dark);
        await tester.tap(find.byTooltip('进入沉浸阅读'));
        await tester.pumpAndSettle();
        expect(find.byType(AppBar), findsNothing);

        await tester.tap(find.byTooltip('输入消息'));
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsOneWidget);
        final send = find.byTooltip('发送');
        expect(send, findsOneWidget);
        // Scaffold 默认 resizeToAvoidBottomInset，键盘 300 高时输入栏与发送
        // 仍在可见区域 844-300 之上；不能仅“控件已构建”却落到键盘后面。
        expect(tester.getRect(send).bottom, lessThanOrEqualTo(544));
        expect(tester.takeException(), isNull);

        await tester.tap(find.byTooltip('收起输入栏'));
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsNothing);
        expect(find.byTooltip('退出沉浸阅读'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      textScale: 2.0,
      size: const Size(390, 844),
      keyboardInset: 300,
      themeMode: ThemeMode.dark,
    );
  });

  testWidgets('切换账号后不继承上一账号的沉浸阅读和输入焦点', (tester) async {
    await _runImmersiveAccountSwitchScenario(tester);
  });
}
