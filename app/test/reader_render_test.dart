import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/device_profile.dart';
import 'package:st_go/core/render_worker.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/core/safe_markdown.dart';
import 'package:st_go/core/session_store.dart';
import 'package:st_go/core/sync_coordinator.dart';
import 'package:st_go/features/reader/reader_page.dart';
import 'package:st_go/features/reader/chat_image.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:st_render_assets/st_render_assets.dart';

/// 首次异步渲染失败，重试成功后交给真实投影管线；用于验证中性错误与手动重试。
class _FailOnceRenderer implements DisplayRenderer {
  int calls = 0;

  @override
  bool get isSynchronous => false;

  @override
  DisplayResult? renderSync(DisplayRequest request) => null;

  @override
  Future<DisplayResult> render({
    required String requestKey,
    required DisplayRequest request,
  }) async {
    calls++;
    if (calls == 1) throw const RenderJobTimeout('fixture');
    return renderDisplay(request);
  }

  @override
  void cancelAll() {}

  @override
  Future<void> dispose() async {}
}

/// 首个请求保持挂起，用于验证隐藏标签变化会 cancelAll 并开启新代次。
class _CancelTrackingRenderer implements DisplayRenderer {
  final List<Completer<DisplayResult>> _pending = [];
  int calls = 0;
  int cancelCalls = 0;

  @override
  bool get isSynchronous => false;

  @override
  DisplayResult? renderSync(DisplayRequest request) => null;

  @override
  Future<DisplayResult> render({
    required String requestKey,
    required DisplayRequest request,
  }) {
    calls++;
    if (calls == 1) {
      final completer = Completer<DisplayResult>();
      _pending.add(completer);
      return completer.future;
    }
    return Future<DisplayResult>.value(renderDisplay(request));
  }

  @override
  void cancelAll() {
    cancelCalls++;
    for (final pending in _pending) {
      if (!pending.isCompleted) pending.completeError(const RenderCancelled());
    }
    _pending.clear();
  }

  @override
  Future<void> dispose() async => cancelAll();
}

class _RenderFakeClient extends SillyTavernClient {
  _RenderFakeClient({super.baseUrl = 'https://st.test'});

  List<ChatMessage> messages = const [];
  Map<String, Object?> settings = const {};
  int settingsCalls = 0;
  String chatVersion = 'v1';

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
  }) async => messages;

  @override
  Future<Map<String, Object?>> settingsGet() async {
    settingsCalls++;
    return settings;
  }
}

ChatMessage _msg(int index, bool isUser, String mes) => ChatMessage(
  index: index,
  name: isUser ? 'You' : 'Alice',
  isUser: isUser,
  sendDate: '2026-12-25 10:00:$index',
  mes: mes,
  swipeId: 0,
  swipes: [mes],
  raw: {
    'name': isUser ? 'You' : 'Alice',
    'is_user': isUser,
    'send_date': '2026-12-25 10:00:$index',
    'mes': mes,
    'swipe_id': 0,
    'swipes': [mes],
  },
);

ChatMessage _systemMsg(int index, String name, String mes) => ChatMessage(
  index: index,
  name: name,
  isUser: false,
  isSystem: true,
  sendDate: '2026-12-25 10:00:$index',
  mes: mes,
  swipeId: 0,
  swipes: [mes],
);

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  String reason = 'condition',
  int maxPumps = 300,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (condition()) return;
  }
  fail('等待超时：$reason');
}

Future<void> _pumpUntilRealAsync(
  WidgetTester tester,
  bool Function() condition, {
  String reason = 'condition',
  int maxPumps = 400,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump();
    if (condition()) return;
  }
  fail('等待超时：$reason');
}

String _previewTextFor(WidgetTester tester, String prefix) {
  final matches = <String>[];
  for (final element in find.byType(RichText).evaluate()) {
    final widget = element.widget as RichText;
    final text = widget.text.toPlainText();
    if (text.contains(prefix)) matches.add(text);
  }
  expect(matches, isNotEmpty, reason: '找不到包含前缀的可见正文');
  return matches.first;
}

bool _hasUnpairedSurrogate(String text) {
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (unit >= 0xD800 && unit <= 0xDBFF) {
      if (i + 1 >= text.length) return true;
      final next = text.codeUnitAt(i + 1);
      if (next < 0xDC00 || next > 0xDFFF) return true;
      i++;
    } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
      return true;
    }
  }
  return false;
}

Future<Widget> _scope({
  required _RenderFakeClient client,
  required StRepository repo,
  required AppDb db,
  required SyncCoordinator coordinator,
  ReaderCacheBudget? budget,
  ChatImageCache? imageCache,
  DisplayRenderer? renderer,
  Key? key,
  String avatar = 'alice.png',
  String baseUrl = 'https://st.test',
  String handle = 'alice',
}) async {
  return ProviderScope(
    key: key,
    overrides: [
      appDbProvider.overrideWithValue(db),
      repositoryProvider.overrideWithValue(repo),
      syncCoordinatorProvider.overrideWithValue(coordinator),
      if (budget != null) readerCacheBudgetProvider.overrideWithValue(budget),
      if (imageCache != null)
        chatImageCacheProvider.overrideWithValue(imageCache),
      initialSessionProvider.overrideWithValue(
        StoredSession(
          baseUrl: baseUrl,
          handle: handle,
          client: {'baseUrl': baseUrl},
        ),
      ),
    ],
    child: MaterialApp(
      home: ReaderPage(avatar: avatar, chat: 'chat1', renderer: renderer),
    ),
  );
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  testWidgets('阅读器：系统楼层的名字与正文含分隔符时不串用渲染缓存', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-sys-key-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()
      ..messages = [
        _systemMsg(0, 'a|b', 'Hello'),
        _systemMsg(1, 'b', 'Hello|a'),
      ];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('Hello|a', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '系统楼层完成渲染',
      );
      expect(
        find.textContaining('Hello|a', findRichText: true),
        findsOneWidget,
      );
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('阅读器：正文标签投影、显示正则、安全清洗与缺失正文提示', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-render-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()
      ..settings = {
        'regex_scripts': [
          {
            'id': 'r1',
            'name': ' rename ',
            'findRegex': '/你好/g',
            'replaceString': '你好呀',
            'placement': [2],
            'markdownOnly': true,
            'disabled': false,
          },
        ],
      }
      ..messages = [
        _msg(
          0,
          false,
          '<content>你好<think>秘密思考</think><bbi_image prompt="猫">HIDDEN_PROMPT</bbi_image><b>粗体</b></content>',
        ),
        _msg(1, true, 'USER_TEXT'),
        _msg(
          2,
          false,
          '<content><script>window.evil=1</script><b>安全内容</b></content>',
        ),
        _msg(3, false, '<think>只有秘密</think>裸的兜底正文'),
      ];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('你好呀', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '组合投影、正则和清洗后的正文',
      );
      expect(client.settingsCalls, greaterThanOrEqualTo(1));
      expect(find.textContaining('秘密思考'), findsNothing);
      expect(find.textContaining('HIDDEN_PROMPT'), findsNothing);
      expect(find.textContaining('[配图]', findRichText: true), findsNothing);
      expect(
        find.textContaining('bbi_image', findRichText: true),
        findsNothing,
      );
      expect(find.textContaining('安全内容', findRichText: true), findsWidgets);
      expect(find.textContaining('粗体', findRichText: true), findsWidgets);
      expect(find.textContaining('window.evil'), findsNothing);
      expect(find.textContaining('只有秘密'), findsNothing);
      expect(find.textContaining('裸的兜底正文'), findsNothing);
      expect(
        find.textContaining('没有完整的 <content>', findRichText: true),
        findsOneWidget,
      );

      // 脱敏正则配置写入的是派生配置，不含原始设置里的敏感字段。
      await tester.runAsync(() async {
        final row = await db.loadKv(
          'regex_config|https://st.test|alice',
          account: 'alice',
        );
        expect(row?.value, isA<Map>());
        final saved = row!.value as Map;
        expect(saved.containsKey('scripts'), isTrue);
        expect(saved.toString(), isNot(contains('api_key')));
      });
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('阅读器：混合大小写配图标签仍隐藏 prompt 并保留配图槽位', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-images-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()
      ..messages = [
        _msg(
          0,
          true,
          '前<BBI_IMAGE prompt="cat">HIDDEN_UPPER</BBI_IMAGE>'
          '<bBi_Image prompt="dog">一只猫</bBi_Image>后',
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

    try {
      await tester.pumpWidget(
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () =>
            find.textContaining('后', findRichText: true).evaluate().isNotEmpty,
        reason: '加载混合大小写配图标签正文',
      );
      expect(find.textContaining('HIDDEN_UPPER'), findsNothing);
      expect(find.textContaining('一只猫'), findsNothing);
      expect(find.textContaining('bbi_image'), findsNothing);
      expect(
        find.textContaining('配图尚未就绪，稍后会自动更新', findRichText: true),
        findsOneWidget,
        reason: '两个配图槽位都应被识别并显示等待占位',
      );
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('正文标签可按角色保存并立即重渲染缓存', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-tags-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()
      ..messages = [
        _msg(0, false, '<content>默认正文</content><main>主标签正文</main>'),
      ];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('默认正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '默认正文标签',
      );
      expect(find.textContaining('主标签正文'), findsNothing);

      await tester.tap(find.byTooltip('正文标签'));
      await tester.pumpAndSettle();
      final tagField = find.byType(TextField).last;
      await tester.enterText(tagField, 'main');
      await tester.tap(find.widgetWithText(FilledButton, '应用'));
      await tester.pumpAndSettle();
      expect(find.textContaining('主标签正文', findRichText: true), findsWidgets);
      expect(find.textContaining('默认正文'), findsNothing);

      await tester.runAsync(() async {
        final saved = await db.loadKv(
          readerCharacterTagsKvKey('https://st.test', 'alice.png'),
          account: 'alice',
        );
        expect(saved?.value, ['main']);
        final global = await db.loadKv(
          readerTagsKvKey('https://st.test'),
          account: 'alice',
        );
        expect(global, isNull);
        final other = await db.loadKv(
          readerCharacterTagsKvKey('https://st.test', 'alice.png'),
          account: 'bob',
        );
        expect(other, isNull);
      });

      // 重新打开页面应读回同一账号的标签偏好。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(
        await _scope(
          key: UniqueKey(),
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('主标签正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '重开后读回标签偏好',
      );
      expect(find.textContaining('默认正文'), findsNothing);
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('角色级覆盖优先于全局、清除后回落，且服务器/账号/角色互不串用', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-char-tags-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
      // 旧版不带服务器身份的键不能自动归属给新作用域。
      await db.saveKv('setting|reader_tags', ['main'], account: 'alice');
    });
    final client = _RenderFakeClient()
      ..messages = [
        _msg(
          0,
          false,
          '<content>默认正文</content><main>主标签正文</main><alt>备选正文</alt>',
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

    Future<void> openReader({
      required _RenderFakeClient useClient,
      required StRepository useRepo,
      required SyncCoordinator useCoordinator,
      String avatar = 'alice.png',
      String baseUrl = 'https://st.test',
      String handle = 'alice',
      String expected = '默认正文',
    }) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(
        await _scope(
          key: UniqueKey(),
          client: useClient,
          repo: useRepo,
          db: db,
          coordinator: useCoordinator,
          avatar: avatar,
          baseUrl: baseUrl,
          handle: handle,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining(expected, findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '等待 $avatar 显示 $expected',
      );
    }

    try {
      await openReader(
        useClient: client,
        useRepo: repo,
        useCoordinator: coordinator,
      );
      // 旧键仍在但被忽略，不能把未知服务器的 main 当成当前偏好。
      expect(find.textContaining('主标签正文'), findsNothing);
      expect(find.textContaining('备选正文'), findsNothing);

      // 1) 当前角色保存独立覆盖 main。
      await tester.tap(find.byTooltip('正文标签'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'main');
      await tester.tap(find.widgetWithText(FilledButton, '应用'));
      await tester.pumpAndSettle();
      await _pumpUntil(
        tester,
        () => find
            .textContaining('主标签正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '角色覆盖 main 生效',
      );
      expect(find.textContaining('默认正文'), findsNothing);

      // 2) 同服务器同账号的另一个角色沿用全局默认，不继承 alice 的覆盖。
      await openReader(
        useClient: client,
        useRepo: repo,
        useCoordinator: coordinator,
        avatar: 'bob.png',
      );
      expect(find.textContaining('主标签正文'), findsNothing);

      // 3) 在 bob 页面把全局默认改为 alt，bob 立即跟随。
      await tester.tap(find.byTooltip('正文标签'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全局默认'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'alt');
      await tester.tap(find.widgetWithText(FilledButton, '应用'));
      await tester.pumpAndSettle();
      await _pumpUntil(
        tester,
        () => find
            .textContaining('备选正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '全局默认 alt 生效',
      );
      expect(find.textContaining('默认正文'), findsNothing);

      await tester.runAsync(() async {
        final global = await db.loadKv(
          readerTagsKvKey('https://st.test'),
          account: 'alice',
        );
        expect(global?.value, ['alt']);
        final bobOverride = await db.loadKv(
          readerCharacterTagsKvKey('https://st.test', 'bob.png'),
          account: 'alice',
        );
        expect(bobOverride, isNull);
        final otherAccount = await db.loadKv(
          readerTagsKvKey('https://st.test'),
          account: 'bob',
        );
        expect(otherAccount, isNull);
        final legacy = await db.loadKv('setting|reader_tags', account: 'alice');
        expect(legacy?.value, ['main'], reason: '旧键保留但不参与读取');
      });

      // 4) 回到 alice：角色覆盖 main 仍然压过新的全局 alt。
      await openReader(
        useClient: client,
        useRepo: repo,
        useCoordinator: coordinator,
        expected: '主标签正文',
      );
      expect(find.textContaining('备选正文'), findsNothing);

      // 5) 清除 alice 的角色覆盖，立刻回落到全局 alt，并删除覆盖行。
      await tester.tap(find.byTooltip('正文标签'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '恢复默认'));
      await tester.pumpAndSettle();
      await _pumpUntil(
        tester,
        () => find
            .textContaining('备选正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '清除覆盖后回落全局 alt',
      );
      expect(find.textContaining('主标签正文'), findsNothing);
      await tester.runAsync(() async {
        final cleared = await db.loadKv(
          readerCharacterTagsKvKey('https://st.test', 'alice.png'),
          account: 'alice',
        );
        expect(cleared, isNull);
      });

      // 6) 同账号名换到另一台服务器，不能读到 st.test 的全局 alt。
      final otherClient = _RenderFakeClient(baseUrl: 'https://other.test')
        ..messages = client.messages;
      final otherRepo = StRepository(
        client: otherClient,
        db: db,
        account: 'alice',
      );
      final otherCoordinator = SyncCoordinator(
        repo: otherRepo,
        idleInterval: const Duration(milliseconds: 25),
        backgroundInterval: const Duration(milliseconds: 20),
        queuePollInterval: const Duration(milliseconds: 15),
        repliedPollInterval: const Duration(milliseconds: 15),
      );
      try {
        await openReader(
          useClient: otherClient,
          useRepo: otherRepo,
          useCoordinator: otherCoordinator,
          baseUrl: 'https://other.test',
        );
        expect(find.textContaining('备选正文'), findsNothing);
        expect(find.textContaining('主标签正文'), findsNothing);
      } finally {
        otherCoordinator.dispose();
        otherClient.close();
      }

      // 7) 同一服务器、同角色名但另一账号，不能读到 alice 的全局 alt。
      final bobRepo = StRepository(client: client, db: db, account: 'bob');
      final bobCoordinator = SyncCoordinator(
        repo: bobRepo,
        idleInterval: const Duration(milliseconds: 25),
        backgroundInterval: const Duration(milliseconds: 20),
        queuePollInterval: const Duration(milliseconds: 15),
        repliedPollInterval: const Duration(milliseconds: 15),
      );
      try {
        await openReader(
          useClient: client,
          useRepo: bobRepo,
          useCoordinator: bobCoordinator,
          avatar: 'alice.png',
          handle: 'bob',
        );
        expect(find.textContaining('备选正文'), findsNothing);
        expect(find.textContaining('主标签正文'), findsNothing);
      } finally {
        bobCoordinator.dispose();
      }
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('超长正文折叠并可展开全文', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-fold-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final long = '${'长' * 12050} END_MARKER';
    final client = _RenderFakeClient()
      ..messages = [_msg(0, false, '<content>$long</content>')];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find.text('展开全文').evaluate().isNotEmpty,
        reason: '超长正文显示折叠按钮',
      );
      expect(find.textContaining('END_MARKER'), findsNothing);
      await tester.tap(find.text('展开全文'));
      await tester.pump();
      await _pumpUntil(
        tester,
        () => find
            .textContaining('END_MARKER', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '展开后显示结尾',
      );
      expect(find.text('收起'), findsOneWidget);
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('超长正文折叠预览不截断代理对表情', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-fold-surrogate-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    // 第 200 个 UTF-16 代码单元正好落在 😀 的高位代理项上。
    final long = '${'a' * 199}😀${'b' * 12000}';
    final client = _RenderFakeClient()
      ..messages = [_msg(0, false, '<content>$long</content>')];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find.text('展开全文').evaluate().isNotEmpty,
        reason: '超长正文显示折叠按钮',
      );
      final preview = _previewTextFor(tester, 'a' * 199);
      expect(preview, contains('😀'), reason: '折叠预览不能把代理对切成孤立高位代理项：$preview');
      expect(_hasUnpairedSurrogate(preview), isFalse, reason: preview);
      expect(preview.contains('\uFFFD'), isFalse, reason: preview);
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('超长正文折叠预览保留完整 ZWJ 字素簇', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-fold-zwj-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    // 第 200 个代码单元落在家庭 emoji 的 ZWJ 序列内部；按字素簇截取
    // 应完整保留该家庭并继续取到 200 个用户可见字符。
    const family = '👨‍👩‍👧‍👦';
    final long = '${'a' * 194}$family${'b' * 12000}';
    final client = _RenderFakeClient()
      ..messages = [_msg(0, false, '<content>$long</content>')];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find.text('展开全文').evaluate().isNotEmpty,
        reason: '超长正文显示折叠按钮',
      );
      final preview = _previewTextFor(tester, 'a' * 194);
      expect(
        preview,
        contains('$family${'b' * 5}…'),
        reason: '折叠预览应按 200 个完整字素簇截取：$preview',
      );
      expect(preview.contains('‍…'), isFalse, reason: preview);
      expect(_hasUnpairedSurrogate(preview), isFalse, reason: preview);
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('低内存通知清空阅读器渲染缓存且保留当前正文', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-pressure-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()
      ..messages = [_msg(0, false, '<content>保留正文</content>')];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('保留正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏正文',
      );
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      expect(state.debugRenderCacheLength, greaterThan(0));
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ReaderPage)),
      );

      container.read(memoryPressureProvider.notifier).onMemoryPressure();
      await tester.pump();

      expect(state.debugRenderCacheLength, 0, reason: '渲染缓存应立即释放');
      expect(
        find.textContaining('保留正文', findRichText: true),
        findsWidgets,
        reason: '清缓存不能丢失当前可见正文',
      );
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('低内存档设备打开阅读器时，渲染窗口容量按预算减半且正文正常', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-lowtier-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()
      ..messages = [_msg(0, false, '<content>低档窗口正文</content>')];
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
          budget: ReaderCacheBudget.lowTier,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('低档窗口正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '低档预算下正文仍正常投影渲染',
      );
      final state = tester.state(find.byType(ReaderPage)) as dynamic;
      expect(state.debugRenderCacheCapacity, 80);
      expect(
        state.debugRenderCacheCapacity,
        ReaderCacheBudget.lowTier.renderCacheCapacity,
      );
      expect(state.debugRenderCacheLength, greaterThan(0));
      expect(state.debugRenderCacheLength, lessThanOrEqualTo(80));
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #1 多标签保留完整父正文、隔离示例并自动接续迟到回复', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-issue1-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()
      ..messages = [
        _msg(
          0,
          false,
          '<content>明确正文<game>未闭合子段</content><maintext>下一段</maintext>',
        ),
        _msg(1, false, '示例 `<content>伪正文</content>`'),
        _msg(2, false, '<content>未闭合正文'),
        _msg(
          3,
          false,
          '<think>隐藏思考</think><content>正常正文<game>有效子段</game></content>'
          '<maintext>正常下一段</maintext>',
        ),
        _msg(
          4,
          false,
          '    <content>R0代码示例假正文</content>\n\n<content>R0缩进后真实正文</content>',
        ),
        _msg(5, false, '- 项\n\n    <maintext>R0列表相对缩进真实正文</maintext>'),
        _msg(
          6,
          false,
          '> 引言\n> ~~~\n> <game>R0引用围栏假正文</game>\n> ~~~\n\n'
          '<content>R0引用后真实正文</content>',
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

    try {
      await tester.pumpWidget(
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('明确正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏加载完成',
      );

      // 通过真实标签弹窗保存多标签配置，不直接改渲染函数返回值。
      await tester.tap(find.byTooltip('正文标签'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).last,
        'content, game, maintext',
      );
      await tester.tap(find.widgetWithText(FilledButton, '应用'));
      await tester.pumpAndSettle();

      await _pumpUntil(
        tester,
        () => find
            .textContaining('正常下一段', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '多标签重渲染完成',
      );
      expect(find.textContaining('明确正文', findRichText: true), findsWidgets);
      expect(find.textContaining('下一段', findRichText: true), findsWidgets);
      expect(find.textContaining('正常正文', findRichText: true), findsWidgets);
      expect(find.textContaining('有效子段', findRichText: true), findsWidgets);
      expect(find.textContaining('未闭合子段'), findsNothing);
      expect(find.textContaining('伪正文'), findsNothing);
      expect(find.textContaining('未闭合正文'), findsNothing);
      expect(find.textContaining('隐藏思考'), findsNothing);
      expect(
        find.textContaining('R0缩进后真实正文', findRichText: true),
        findsWidgets,
      );
      expect(
        find.textContaining('R0列表相对缩进真实正文', findRichText: true),
        findsWidgets,
      );
      expect(
        find.textContaining('R0引用后真实正文', findRichText: true),
        findsWidgets,
      );
      expect(find.textContaining('R0代码示例假正文'), findsNothing);
      expect(find.textContaining('R0引用围栏假正文'), findsNothing);
      expect(find.textContaining('尚未完整闭合', findRichText: true), findsOneWidget);
      expect(
        find.textContaining('隐藏块、代码示例或转义文本内', findRichText: true),
        findsOneWidget,
      );

      // 电脑端追加迟到回复：没有点刷新或重进页面，自动完成快照与正文更新。
      client.messages = [
        ...client.messages,
        _msg(
          7,
          false,
          '<content>迟到正文<game>迟到未闭合</content><maintext>迟到尾段</maintext>',
        ),
      ];
      client.chatVersion = 'v2';
      await _pumpUntil(
        tester,
        () => find
            .textContaining('迟到尾段', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '免刷新自动同步迟到回复',
        maxPumps: 400,
      );
      expect(find.textContaining('迟到正文', findRichText: true), findsWidgets);
      expect(find.textContaining('迟到未闭合'), findsNothing);
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('阅读器：单换行正文分段显示、原始消息不变且段间距偏好生效', (tester) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody = '<content>雨停了。\n她推开门，风从走廊尽头吹来。</content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-prose-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
      await db.saveKv(readerStyleKvKey('https://st.test'), {
        'font': 16.0,
        'line': 1.6,
        'para': 1.75,
      }, account: 'alice');
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () =>
            tester
                .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
                .any(
                  (w) => w.data.contains('雨停了') && w.paragraphSpacing == 28.0,
                ) &&
            find
                .textContaining('她推开门', findRichText: true)
                .evaluate()
                .isNotEmpty,
        reason: '单换行正文与账号阅读样式完成渲染',
      );
      final first = find.textContaining('雨停了', findRichText: true);
      final second = find.textContaining('她推开门', findRichText: true);
      expect(first, findsOneWidget);
      expect(second, findsOneWidget);
      expect(
        tester.getRect(second).top,
        greaterThanOrEqualTo(tester.getRect(first).bottom + 20),
        reason: '字号 16、段间距 1.75 倍应产生可见段间留白',
      );
      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .where((w) => w.data.contains('雨停了'))
          .single;
      expect(rendered.style?.fontSize, 16);
      expect(rendered.style?.height, 1.6);
      expect(rendered.paragraphSpacing, closeTo(16 * 1.75, 0.001));
      expect(
        client.messages.single.mes,
        rawBody,
        reason: '段落增强只发生在显示层，不能改写服务器原始正文',
      );
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #8：阅读器不显示残缺配图提示词，代码示例也不误报配图占位', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-bbi-projection-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final rawBody = r'''<content>正文开头
```html
<bbi_image>FENCED_PROMPT</bbi_image>
```
`<bbi_image>INLINE_PROMPT</bbi_image>`
<bbi_image>COMPLETE_PROMPT_SECRET</bbi_image>
正文结尾</content>
<bbi_image>UNCLOSED_PROMPT_SECRET''';
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('正文结尾', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '配图正文示例完成渲染',
      );
      expect(
        find.textContaining('FENCED_PROMPT', findRichText: true),
        findsOneWidget,
        reason: '围栏里的示例应作为代码正文保留',
      );
      expect(
        find.textContaining('INLINE_PROMPT', findRichText: true),
        findsOneWidget,
        reason: '行内代码里的示例应作为正文保留',
      );
      expect(
        find.textContaining('COMPLETE_PROMPT_SECRET', findRichText: true),
        findsNothing,
        reason: '完整配图块的提示词不能显示给读者',
      );
      expect(
        find.textContaining('UNCLOSED_PROMPT_SECRET', findRichText: true),
        findsNothing,
        reason: '残缺配图块也必须隐藏提示词',
      );
      expect(
        find.byKey(const ValueKey('chat-image-pending-0')),
        findsOneWidget,
        reason: '只有真实完整块计入等待配图占位',
      );
      expect(
        find.textContaining('还有', findRichText: true),
        findsNothing,
        reason: '代码示例与残缺块不应被当作待加载配图',
      );
      expect(find.text('配图尚未就绪，稍后会自动更新'), findsOneWidget);
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R2：混排 Markdown 与 HTML 走真实 Markdown 渲染并保留代码示例', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**粗体正文**\n\n'
        '> 引用段落\n\n'
        '<div class="card"><strong>卡片</strong></div>\n\n'
        '*斜体结尾*\n\n'
        '```txt\n<div>CODE_TEXT</div>\n```\n</content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-mixed-html-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => tester
            .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
            .any((w) => w.data.contains('粗体正文')),
        reason: '混排 Markdown 与 HTML 完成渲染',
      );

      final markdowns = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .where((w) => w.data.contains('粗体正文'))
          .toList();
      expect(
        markdowns,
        hasLength(1),
        reason: '混排正文应走 SafeMarkdown，而不是整楼 HtmlWidget',
      );
      final rendered = markdowns.single;
      expect(rendered.data, contains('**粗体正文**'));
      expect(rendered.data, contains('> 引用段落'));
      expect(
        rendered.data,
        contains('<div class="card"><strong>卡片</strong></div>'),
      );
      expect(rendered.data, contains('*斜体结尾*'));
      expect(rendered.data, contains('```txt\n<div>CODE_TEXT</div>\n```'));
      expect(
        find.textContaining('**粗体正文**', findRichText: true),
        findsNothing,
        reason: '显示层不得把 Markdown 粗体标记残留为字面星号',
      );
      expect(
        find.textContaining('CODE_TEXT', findRichText: true),
        findsOneWidget,
        reason: '围栏内 HTML 示例应作为代码文字保留',
      );
      expect(client.messages.single.mes, rawBody, reason: '仅改变显示渲染，不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：内联隐藏样式与 hidden 正文不在阅读器显示', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**可见正文**\n\n'
        '<span style="display:none">HIDE_INLINE_STYLE</span>\n\n'
        '<div style="visibility: hidden">HIDE_VISIBILITY</div>\n\n'
        '<div hidden>HIDE_BOOL<span>HIDE_CHILD</span></div>\n\n'
        '结尾可见</content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-hidden-html-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => tester
            .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
            .any((w) => w.data.contains('可见正文')),
        reason: '隐藏样式正文完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('可见正文'));
      expect(rendered.data, contains('**可见正文**'));
      expect(rendered.data, contains('结尾可见'));
      expect(rendered.data, isNot(contains('HIDE_')));
      expect(find.textContaining('可见正文', findRichText: true), findsOneWidget);
      expect(find.textContaining('结尾可见', findRichText: true), findsOneWidget);
      expect(
        find.textContaining('HIDE_', findRichText: true),
        findsNothing,
        reason: 'display:none / visibility:hidden / hidden 的内容不能显示',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：内联样式级联覆盖不会被阅读器误隐藏', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**级联可见正文**\n\n'
        '<span style="display:none;display:block">SHOW_LATER_DISPLAY</span>\n\n'
        '<span style="display:block!important;display:none">'
        'SHOW_IMPORTANT</span>\n\n'
        '<span style="visibility:hidden;visibility:visible">'
        'SHOW_VISIBLE</span>\n\n'
        '<span style="display:none ! important">HIDE_SPACED</span>\n\n'
        '级联结尾</content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-hidden-cascade-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => tester
            .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
            .any((w) => w.data.contains('级联可见正文')),
        reason: '级联样式正文完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('级联可见正文'));
      expect(rendered.data, contains('**级联可见正文**'));
      expect(rendered.data, contains('SHOW_LATER_DISPLAY'));
      expect(rendered.data, contains('SHOW_IMPORTANT'));
      expect(rendered.data, contains('SHOW_VISIBLE'));
      expect(rendered.data, contains('级联结尾'));
      expect(rendered.data, isNot(contains('HIDE_')));
      expect(find.textContaining('HIDE_', findRichText: true), findsNothing);
      expect(
        find.textContaining('SHOW_LATER_DISPLAY', findRichText: true),
        findsOneWidget,
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：未展开 details 的正文不在阅读器显示', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**阅读详情**\n\n'
        '<details><summary>DETAILS_SUMMARY</summary>'
        '<p>DETAILS_HIDDEN_BODY</p></details>'
        '<details open><summary>OPEN_SUMMARY</summary>'
        '<p>OPEN_DETAILS_BODY</p></details></content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-details-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => tester
            .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
            .any((w) => w.data.contains('DETAILS_SUMMARY')),
        reason: 'details 内容完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('DETAILS_SUMMARY'));
      expect(rendered.data, contains('DETAILS_SUMMARY'));
      expect(rendered.data, contains('OPEN_SUMMARY'));
      expect(rendered.data, contains('OPEN_DETAILS_BODY'));
      expect(rendered.data, isNot(contains('DETAILS_HIDDEN_BODY')));
      expect(
        find.textContaining('DETAILS_HIDDEN_BODY', findRichText: true),
        findsNothing,
      );
      expect(
        find.textContaining('OPEN_DETAILS_BODY', findRichText: true),
        findsOneWidget,
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：未展开 dialog 的正文不在阅读器显示', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**对话窗口**\n\n'
        '<dialog class="modal"><p>DIALOG_HIDDEN_BODY</p></dialog>'
        '<dialog open="false"><p>DIALOG_OPEN_BODY</p></dialog>'
        '<dialog><p>DIALOG_NESTED_OUTER</p>'
        '<dialog open><p>DIALOG_NESTED_INNER</p></dialog></dialog></content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-dialog-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('DIALOG_OPEN_BODY', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '展开 dialog 的正文完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('DIALOG_OPEN_BODY'));
      expect(rendered.data, contains('DIALOG_OPEN_BODY'));
      expect(rendered.data, isNot(contains('DIALOG_HIDDEN_BODY')));
      expect(rendered.data, isNot(contains('DIALOG_NESTED_OUTER')));
      expect(rendered.data, isNot(contains('DIALOG_NESTED_INNER')));
      expect(
        find.textContaining('DIALOG_', findRichText: true),
        findsOneWidget,
        reason: '仅展开 dialog 的正文可见，未展开及嵌套内容不能显示',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：非 void 自闭合隐藏容器不在阅读器泄漏正文', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**自闭合隐藏**\n\n'
        '<div hidden/>WIDGET_HIDE_DIV</div>\n\n'
        '<dialog/>WIDGET_HIDE_DIALOG</dialog>\n\n'
        '<details/>WIDGET_HIDE_DETAILS</details>\n\n'
        '<p>WIDGET_SELFCLOSING_VISIBLE</p></content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-selfclosing-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('WIDGET_SELFCLOSING_VISIBLE', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '可见正文完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('WIDGET_SELFCLOSING_VISIBLE'));
      expect(rendered.data, contains('WIDGET_SELFCLOSING_VISIBLE'));
      expect(rendered.data, isNot(contains('WIDGET_HIDE_')));
      expect(
        find.textContaining('WIDGET_HIDE_', findRichText: true),
        findsNothing,
        reason: '自闭合非 void 隐藏容器不得把后代正文降级为可见',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：浏览器隐藏容器不在阅读器泄漏正文', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**遗留隐藏容器**\n\n'
        '<noembed>WIDGET_HIDE_NOEMBED</noembed>\n\n'
        '<noframes>WIDGET_HIDE_NOFRAMES</noframes>\n\n'
        '<datalist><option>WIDGET_HIDE_DATALIST</option></datalist>\n\n'
        '<progress value="1">WIDGET_HIDE_PROGRESS</progress>\n\n'
        '<meter value="1">WIDGET_HIDE_METER</meter>\n\n'
        '<fencedframe>WIDGET_HIDE_FENCEDFRAME</fencedframe>\n\n'
        '<ruby>漢<rp>(</rp><rt>kan</rt></ruby>\n\n'
        '<p>WIDGET_LEGACY_VISIBLE</p></content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-noembed-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('WIDGET_LEGACY_VISIBLE', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '遗留隐藏容器块的可见正文完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('WIDGET_LEGACY_VISIBLE'));
      expect(rendered.data, contains('WIDGET_LEGACY_VISIBLE'));
      expect(rendered.data, isNot(contains('WIDGET_HIDE_')));
      expect(rendered.data, contains('漢kan'));
      expect(rendered.data, isNot(contains('(')));
      expect(
        find.textContaining('WIDGET_HIDE_', findRichText: true),
        findsNothing,
        reason: '浏览器隐藏的原始文本与 fallback 容器正文不得泄漏',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：content-visibility hidden 块级正文不在阅读器泄漏', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**CSS 隐藏容器**\n\n'
        '<div style="content-visibility:hidden">'
        '<p>WIDGET_HIDE_CONTENT_VISIBILITY</p></div>\n\n'
        '<span style="display:inline;content-visibility:hidden">'
        'WIDGET_VISIBLE_INLINE</span>\n\n'
        '<menu style="content-visibility:hidden">'
        'WIDGET_HIDE_MENU_TAG</menu>\n\n'
        '<div style="visibility:hidden">WIDGET_HIDE_VISIBILITY_PARENT'
        '<span style="visibility:visible">WIDGET_VISIBLE_OVERRIDE</span></div>\n\n'
        '<p>WIDGET_CV_VISIBLE</p></content>';
    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-content-visibility-',
    );
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('WIDGET_CV_VISIBLE', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: 'content-visibility 块的可见正文完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('WIDGET_CV_VISIBLE'));
      expect(rendered.data, contains('WIDGET_CV_VISIBLE'));
      expect(rendered.data, contains('WIDGET_VISIBLE_INLINE'));
      expect(rendered.data, isNot(contains('WIDGET_HIDE_CONTENT_VISIBILITY')));
      expect(rendered.data, isNot(contains('WIDGET_HIDE_MENU_TAG')));
      expect(rendered.data, contains('WIDGET_VISIBLE_OVERRIDE'));
      expect(rendered.data, isNot(contains('WIDGET_HIDE_VISIBILITY_PARENT')));
      expect(
        find.textContaining(
          'WIDGET_HIDE_CONTENT_VISIBILITY',
          findRichText: true,
        ),
        findsNothing,
        reason: '块级 content-visibility:hidden 正文不得泄漏',
      );
      expect(
        find.textContaining('WIDGET_HIDE_MENU_TAG', findRichText: true),
        findsNothing,
        reason: '标准块级 menu 的 content-visibility:hidden 正文不得泄漏',
      );
      expect(
        find.textContaining('WIDGET_VISIBLE_OVERRIDE', findRichText: true),
        findsOneWidget,
        reason: 'visibility:visible 后代应保持可见',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R2：BBI 槽位按原段落顺序插入图片与等待提示', (tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>BEFORE_TEXT\n\n'
        '<bbi_image>FIRST_PROMPT</bbi_image>\n\n'
        'MIDDLE_TEXT\n\n'
        '<bbi_image>SECOND_PROMPT</bbi_image>\n\n'
        'AFTER_TEXT</content>';
    final base = _msg(0, false, rawBody);
    final message = ChatMessage(
      index: base.index,
      name: base.name,
      isUser: base.isUser,
      sendDate: base.sendDate,
      mes: base.mes,
      swipeId: base.swipeId,
      swipes: base.swipes,
      raw: {
        ...base.raw,
        'extra': {
          'bbiImage': {
            '0': {
              'first': [
                {
                  'status': 'ready',
                  'prompt': '<bbi_image>FIRST_PROMPT</bbi_image>',
                  'path': '/user/images/first.png',
                  'slotSeq': 0,
                  'createdAt': 1,
                },
              ],
            },
          },
        },
      },
    );
    final tempDir = Directory.systemTemp.createTempSync('stgo-bbi-slots-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [message];
    final repo = StRepository(client: client, db: db, account: 'alice');
    final imageCache = ChatImageCache(
      fetch: (path) async => base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAFgwJ/lK3G7wAAAABJRU5ErkJggg==',
      ),
    );
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    double topOf(String text) {
      final finder = find.textContaining(text, findRichText: true);
      expect(finder, findsOneWidget, reason: '找不到正文段落 $text');
      return tester.getTopLeft(finder).dy;
    }

    try {
      await tester.pumpWidget(
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
          imageCache: imageCache,
        ),
      );
      final tileKey = const ValueKey(
        'chat-image-tile-0-0-/user/images/first.png',
      );
      await _pumpUntil(
        tester,
        () => find.byKey(tileKey).evaluate().isNotEmpty,
        reason: '第一槽配图完成渲染',
      );

      expect(
        find.textContaining('FIRST_PROMPT', findRichText: true),
        findsNothing,
        reason: '配图提示词不得泄漏为正文',
      );
      expect(
        find.textContaining('SECOND_PROMPT', findRichText: true),
        findsNothing,
        reason: '缺失图片的提示词也不得泄漏',
      );
      final before = topOf('BEFORE_TEXT');
      final image = tester.getTopLeft(find.byKey(tileKey)).dy;
      final middle = topOf('MIDDLE_TEXT');
      final pending = tester
          .getTopLeft(find.byKey(const ValueKey('chat-image-pending-0')))
          .dy;
      final after = topOf('AFTER_TEXT');
      expect(image, greaterThan(before), reason: '首槽图片应在 BEFORE_TEXT 之后');
      expect(image, lessThan(middle), reason: '首槽图片应在 MIDDLE_TEXT 之前');
      expect(pending, greaterThan(middle), reason: '第二槽等待提示应在 MIDDLE_TEXT 之后');
      expect(pending, lessThan(after), reason: '第二槽等待提示应在 AFTER_TEXT 之前');
      expect(find.text('还有 1 张配图尚未就绪，稍后会自动更新'), findsOneWidget);
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      imageCache.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R2：HTML 模式 BBI 槽位也按原段落位置渲染', (tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content><div>HTML_BEFORE</div>'
        '<bbi_image>HTML_FIRST</bbi_image>'
        '<div>HTML_AFTER</div></content>';
    final base = _msg(0, false, rawBody);
    final message = ChatMessage(
      index: base.index,
      name: base.name,
      isUser: base.isUser,
      sendDate: base.sendDate,
      mes: base.mes,
      swipeId: base.swipeId,
      swipes: base.swipes,
      raw: {
        ...base.raw,
        'extra': {
          'bbiImage': {
            '0': {
              'first': [
                {
                  'status': 'ready',
                  'prompt': '<bbi_image>HTML_FIRST</bbi_image>',
                  'path': '/user/images/html-first.png',
                  'slotSeq': 0,
                  'createdAt': 1,
                },
              ],
            },
          },
        },
      },
    );
    final tempDir = Directory.systemTemp.createTempSync('stgo-bbi-html-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [message];
    final repo = StRepository(client: client, db: db, account: 'alice');
    final imageCache = ChatImageCache(
      fetch: (path) async => base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAFgwJ/lK3G7wAAAABJRU5ErkJggg==',
      ),
    );
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    try {
      await tester.pumpWidget(
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
          imageCache: imageCache,
        ),
      );
      final tileKey = const ValueKey(
        'chat-image-tile-0-0-/user/images/html-first.png',
      );
      await _pumpUntil(
        tester,
        () =>
            find.byType(HtmlWidget).evaluate().isNotEmpty &&
            find.byKey(tileKey).evaluate().isNotEmpty,
        reason: 'HTML 模式和槽位配图完成渲染',
      );
      expect(find.byType(HtmlWidget), findsOneWidget);
      final before = tester
          .getTopLeft(find.textContaining('HTML_BEFORE', findRichText: true))
          .dy;
      final image = tester.getTopLeft(find.byKey(tileKey)).dy;
      final after = tester
          .getTopLeft(find.textContaining('HTML_AFTER', findRichText: true))
          .dy;
      expect(image, greaterThan(before));
      expect(image, lessThan(after));
      expect(
        find.textContaining('HTML_FIRST', findRichText: true),
        findsNothing,
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      imageCache.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：hidden 属性被显式 display 覆盖后的正文在阅读器可见', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**hidden 覆盖**\n\n'
        '<p hidden style="display:block">WIDGET_HIDDEN_BLOCK</p>\n\n'
        '<div hidden style="display:flex;visibility:hidden">'
        '<span style="visibility:visible">WIDGET_HIDDEN_VISIBLE_CHILD</span>'
        '</div>\n\n'
        '<p hidden="until-found" style="content-visibility:visible">'
        'WIDGET_UNTIL_VISIBLE</p>\n\n'
        '<p hidden>WIDGET_HIDE_PLAIN</p>\n\n'
        '<p hidden="until-found">WIDGET_HIDE_UNTIL</p></content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-hidden-attr-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('WIDGET_UNTIL_VISIBLE', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: 'hidden 覆盖内容完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('WIDGET_UNTIL_VISIBLE'));
      expect(rendered.data, contains('WIDGET_HIDDEN_BLOCK'));
      expect(rendered.data, contains('WIDGET_HIDDEN_VISIBLE_CHILD'));
      expect(rendered.data, contains('WIDGET_UNTIL_VISIBLE'));
      expect(rendered.data, isNot(contains('WIDGET_HIDE_PLAIN')));
      expect(rendered.data, isNot(contains('WIDGET_HIDE_UNTIL')));
      expect(
        find.textContaining('WIDGET_HIDDEN_BLOCK', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('WIDGET_HIDDEN_VISIBLE_CHILD', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('WIDGET_UNTIL_VISIBLE', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('WIDGET_HIDE_', findRichText: true),
        findsNothing,
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：opacity:0 隐藏子树不在阅读器显示，可见正文保留', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**opacity**\n\n'
        '<p>OPACITY_BEFORE</p>\n\n'
        '<div style="opacity:0"><p>OPACITY_HIDE_ZERO</p>'
        '<p style="opacity:1;visibility:visible">OPACITY_HIDE_CHILD</p></div>\n\n'
        '<p style="opacity:calc(1 - 1)">OPACITY_HIDE_CALC</p>\n\n'
        '<p style="opacity:0.01">OPACITY_SHOW_TINY</p>\n\n'
        '<p style="opacity:0;opacity:1">OPACITY_SHOW_OVERRIDE</p></content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-opacity-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('OPACITY_SHOW_TINY', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: 'opacity 可见正文完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('OPACITY_SHOW_TINY'));
      expect(rendered.data, contains('OPACITY_BEFORE'));
      expect(rendered.data, contains('OPACITY_SHOW_TINY'));
      expect(rendered.data, contains('OPACITY_SHOW_OVERRIDE'));
      expect(rendered.data, isNot(contains('OPACITY_HIDE_')));
      expect(
        find.textContaining('OPACITY_SHOW_TINY', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('OPACITY_HIDE_', findRichText: true),
        findsNothing,
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：同消息样式表 class 隐藏不在阅读器泄漏正文', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**CSS**\n\n'
        '<style>'
        '.hidden { display: none; }'
        '.secret { visibility: hidden; }'
        '.show { visibility: visible; }'
        '</style>\n\n'
        '<p>CSS_BEFORE</p>\n\n'
        '<div class="hidden"><span>CSS_HIDE_CLASS</span></div>\n\n'
        '<div class="secret">CSS_HIDE_PARENT'
        '<span class="show">CSS_SHOW_CHILD</span></div></content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-css-sheet-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('CSS_BEFORE', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '样式表隐藏正文完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('CSS_BEFORE'));
      expect(rendered.data, contains('CSS_BEFORE'));
      expect(rendered.data, contains('CSS_SHOW_CHILD'));
      expect(rendered.data, isNot(contains('CSS_HIDE_')));
      expect(rendered.data, isNot(contains('<style')));
      expect(
        find.textContaining('CSS_SHOW_CHILD', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('CSS_HIDE_', findRichText: true),
        findsNothing,
        reason: '样式表隐藏的 class 正文不得泄漏',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：安全呈现样式经真实 ReaderPage 保留且危险声明被清除', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content><div style="color: rgb(255, 0, 0); '
        'background-color: rgb(33, 52, 75); border-radius: 8px; '
        'padding: 6px; position: fixed; '
        'background-image: url(http://evil.invalid/leak.png)">'
        'STYLE_SAFE_CARD</div></content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-style-card-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('STYLE_SAFE_CARD', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: 'HTML 卡片样式渲染完成',
      );

      final html = tester
          .widgetList<HtmlWidget>(find.byType(HtmlWidget))
          .singleWhere((w) => w.html.contains('STYLE_SAFE_CARD'))
          .html;
      expect(html, contains('color: rgb(255, 0, 0)'));
      expect(html, contains('background-color: rgb(33, 52, 75)'));
      expect(html, contains('border-radius: 8px'));
      expect(html, contains('padding: 6px'));
      expect(html, isNot(contains('position: fixed')));
      expect(html, isNot(contains('url(')));
      expect(
        find.textContaining('STYLE_SAFE_CARD', findRichText: true),
        findsOneWidget,
      );
      expect(client.messages.single.mes, rawBody, reason: '仅改变显示渲染，不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：同消息后代与子代选择器隐藏不泄漏正文', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**CSS_COMPLEX**\n\n'
        '<style>'
        '.card .secret { visibility: hidden; }'
        '.card .secret .show { visibility: visible; }'
        '.card > .gone { display: none; }'
        '</style>\n\n'
        '<p>CSS_COMPLEX_BEFORE</p>\n\n'
        '<div class="card">CARD_VISIBLE'
        '<div class="secret">HIDE_DESC'
        '<span class="show">SHOW_DESC_OVERRIDE</span></div>'
        '<div class="gone">HIDE_DIRECT</div>'
        '<div class="wrapper"><div class="gone">SHOW_NON_DIRECT</div></div>'
        '</div></content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-css-complex-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('CSS_COMPLEX_BEFORE', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '复合选择器隐藏正文完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('CSS_COMPLEX_BEFORE'));
      expect(rendered.data, contains('CARD_VISIBLE'));
      expect(rendered.data, contains('SHOW_DESC_OVERRIDE'));
      expect(rendered.data, contains('SHOW_NON_DIRECT'));
      expect(rendered.data, isNot(contains('HIDE_DESC')));
      expect(rendered.data, isNot(contains('HIDE_DIRECT')));
      expect(rendered.data, isNot(contains('<style')));
      expect(
        find.textContaining('SHOW_DESC_OVERRIDE', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('HIDE_', findRichText: true),
        findsNothing,
        reason: '后代与子代选择器隐藏的正文不得泄漏',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：同消息属性选择器隐藏不泄漏正文', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**CSS_ATTR**\n\n'
        '<style>'
        '.card[data-state="closed"] .body { display: none; }'
        '[data-flag] { visibility: hidden; }'
        '</style>\n\n'
        '<p>ATTR_BEFORE</p>\n\n'
        '<div class="card" data-state="closed">CARD_VISIBLE'
        '<span class="body">HIDE_ATTR_BODY</span></div>\n'
        '<div class="card" data-state="open">'
        '<span class="body">SHOW_ATTR_OPEN</span></div>\n'
        '<div data-flag>HIDE_ATTR_FLAG</div>\n</content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-css-attr-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('ATTR_BEFORE', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '属性选择器隐藏正文完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('ATTR_BEFORE'));
      expect(rendered.data, contains('CARD_VISIBLE'));
      expect(rendered.data, contains('SHOW_ATTR_OPEN'));
      expect(rendered.data, isNot(contains('HIDE_ATTR_BODY')));
      expect(rendered.data, isNot(contains('HIDE_ATTR_FLAG')));
      expect(rendered.data, isNot(contains('data-state')));
      expect(rendered.data, isNot(contains('<style')));
      expect(
        find.textContaining('SHOW_ATTR_OPEN', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('HIDE_ATTR_', findRichText: true),
        findsNothing,
        reason: '属性选择器隐藏的正文不得泄漏',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：选择器列表引号逗号不破坏属性隐藏', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**CSS_COMMA**\n\n'
        '<style>'
        '[data-state="hidden,a"] { display: none; }'
        '[data-tag="x,y"], .listed-hidden { visibility: hidden; }'
        '</style>\n\n'
        '<p>COMMA_BEFORE</p>\n\n'
        '<div data-state="hidden,a">HIDE_COMMA_ATTR</div>\n'
        '<p data-state="visible">SHOW_AFTER_COMMA</p>\n'
        '<div data-tag="x,y">HIDE_COMMA_LIST</div>\n'
        '<div class="listed-hidden">HIDE_LIST_SECOND</div>\n</content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-css-comma-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('COMMA_BEFORE', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '逗号属性选择器隐藏正文完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('COMMA_BEFORE'));
      expect(rendered.data, contains('SHOW_AFTER_COMMA'));
      expect(rendered.data, isNot(contains('HIDE_COMMA_ATTR')));
      expect(rendered.data, isNot(contains('HIDE_COMMA_LIST')));
      expect(rendered.data, isNot(contains('HIDE_LIST_SECOND')));
      expect(rendered.data, isNot(contains('data-state')));
      expect(rendered.data, isNot(contains('data-tag')));
      expect(rendered.data, isNot(contains('<style')));
      expect(
        find.textContaining('SHOW_AFTER_COMMA', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('HIDE_', findRichText: true),
        findsNothing,
        reason: '引号逗号选择器隐藏的正文不得泄漏',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：可见后代不能恢复嵌套硬隐藏子树', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**CSS_NEST**\n\n'
        '<style>.vis { visibility: hidden; }</style>\n\n'
        '<div class="vis">HIDE_VIS_PARENT'
        '<div style="display:none"><span style="visibility:visible">'
        'HIDE_NESTED_DISPLAY</span></div>'
        '<span style="visibility:visible">SHOW_NEST_VISIBLE</span></div>'
        '</content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-vis-nest-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('SHOW_NEST_VISIBLE', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: 'visibility 恢复与嵌套硬隐藏子树过滤完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('SHOW_NEST_VISIBLE'));
      expect(rendered.data, contains('SHOW_NEST_VISIBLE'));
      expect(rendered.data, isNot(contains('HIDE_VIS_PARENT')));
      expect(rendered.data, isNot(contains('HIDE_NESTED_DISPLAY')));
      expect(rendered.data, isNot(contains('HIDE_')));
      expect(rendered.data, isNot(contains('display:none')));
      expect(rendered.data, isNot(contains('<style')));
      expect(
        find.textContaining('HIDE_', findRichText: true),
        findsNothing,
        reason: '嵌套硬隐藏子树内的正文不得由可见后代恢复',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：同消息屏幕媒体查询隐藏不泄漏正文', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**CSS_MEDIA**\n\n'
        '<style>'
        '@media screen { .screen-hidden { display: none; } }'
        '@media print { .print-visible { display: none; } }'
        '@media screen { @media print { .nested-print { display: none; } } }'
        '</style>\n\n'
        '<div class="screen-hidden">HIDE_SCREEN_MEDIA</div>'
        '<div class="print-visible">SHOW_PRINT_MEDIA</div>'
        '<div class="nested-print">SHOW_NESTED_PRINT_MEDIA</div>'
        '</content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-media-hide-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('SHOW_PRINT_MEDIA', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '屏幕媒体查询隐藏完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('SHOW_PRINT_MEDIA'));
      expect(rendered.data, contains('SHOW_PRINT_MEDIA'));
      expect(rendered.data, isNot(contains('HIDE_SCREEN_MEDIA')));
      expect(rendered.data, isNot(contains('HIDE_')));
      expect(rendered.data, isNot(contains('display:none')));
      expect(rendered.data, isNot(contains('<style')));
      expect(
        find.textContaining('HIDE_', findRichText: true),
        findsNothing,
        reason: '屏幕媒体查询隐藏正文不得泄漏',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：同消息兄弟组合符选择器隐藏不泄漏正文', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**CSS_SIBLING**\n\n'
        '<style>'
        '.lead + .adjacent { display: none; }'
        '.lead ~ .following { visibility: hidden; }'
        '.vis ~ .vis-target { visibility: hidden; }'
        '.restore + .restore-sibling { display: none; }'
        '</style>\n\n'
        '<div class="lead">LEAD</div>'
        '<div class="adjacent">HIDE_ADJACENT</div>\n'
        '<div class="following">HIDE_FOLLOWING</div>\n'
        '<div class="vis">VIS</div>'
        '<div class="vis-target">VIS_PARENT'
        '<span class="restore" style="visibility:visible">SHOW_RESTORE</span> '
        '<span class="restore-sibling">HIDE_RESTORE_SIBLING</span>'
        '</div>\n'
        '<div class="tail">SHOW_TAIL</div>'
        '</content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-sibling-hide-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('SHOW_TAIL', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '兄弟组合符隐藏完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('SHOW_TAIL'));
      for (final marker in ['LEAD', 'SHOW_RESTORE', 'SHOW_TAIL']) {
        expect(rendered.data, contains(marker), reason: marker);
      }
      expect(rendered.data, isNot(contains('HIDE_')));
      expect(rendered.data, isNot(contains('VIS_PARENT')));
      expect(rendered.data, isNot(contains('<style')));
      expect(
        find.textContaining('HIDE_', findRichText: true),
        findsNothing,
        reason: '兄弟组合符隐藏正文不得泄漏',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：同消息逻辑伪类选择器隐藏不泄漏正文', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**CSS_PSEUDO**\n\n'
        '<style>'
        '.note:not(.open) { display: none; }'
        ':where(.legacy-hidden) { display: none; }'
        ':is(.card .secret, .alt-secret) { display: none; }'
        '.card:not(.closed) .body { visibility: hidden; }'
        '</style>\n\n'
        '<div class="note">HIDE_NOTE_CLOSED</div>'
        '<div class="note open">SHOW_NOTE_OPEN</div>'
        '<div class="legacy-hidden">HIDE_WHERE</div>'
        '<div class="card"><div class="secret">HIDE_IS_DESC</div>'
        '<div class="ok">SHOW_CARD_OK</div></div>'
        '<div class="alt-secret">HIDE_IS_LIST</div>'
        '<div class="secret">SHOW_SECRET_OUTSIDE_CARD</div>'
        '<div class="card closed"><div class="body">SHOW_CLOSED_NOT</div>'
        '</div>'
        '<div class="card"><div class="body">HIDE_CARD_OPEN_BODY</div></div>'
        '</content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-pseudo-hide-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('SHOW_CLOSED_NOT', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '逻辑伪类隐藏完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('SHOW_CLOSED_NOT'));
      for (final marker in [
        'SHOW_NOTE_OPEN',
        'SHOW_CARD_OK',
        'SHOW_SECRET_OUTSIDE_CARD',
        'SHOW_CLOSED_NOT',
      ]) {
        expect(rendered.data, contains(marker), reason: marker);
      }
      expect(rendered.data, isNot(contains('HIDE_')));
      expect(rendered.data, isNot(contains('<style')));
      expect(
        find.textContaining('HIDE_', findRichText: true),
        findsNothing,
        reason: '逻辑伪类隐藏正文不得泄漏',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：同消息 :is()/:where() 宽容丢弃未知伪类且不泄漏正文', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**CSS_FORGIVE**\n\n'
        '<style>'
        '.forgive-is:is(.hot, :bogus) { display: none; }'
        '.forgive-where:where(:unknown-pseudo, .hot) { display: none; }'
        '.all-bogus:is(:bogus) { display: none; }'
        '.not-strict:not(.hot, :bogus) { display: none; }'
        '.syntax-guard:is(.hot, .wrong[) { display: none; }'
        '</style>\n\n'
        '<div class="forgive-is hot">HIDE_IS_FORGIVE</div>'
        '<div class="forgive-is">SHOW_IS_NOT_HOT</div>'
        '<div class="forgive-where hot">HIDE_WHERE_FORGIVE</div>'
        '<div class="all-bogus">SHOW_IS_ALL_BOGUS</div>'
        '<div class="not-strict">SHOW_NOT_STRICT</div>'
        '<div class="syntax-guard hot">SHOW_SYNTAX_GUARD</div>'
        '</content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-forgive-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('SHOW_SYNTAX_GUARD', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '宽容逻辑伪类隐藏完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('SHOW_SYNTAX_GUARD'));
      for (final marker in [
        'SHOW_IS_NOT_HOT',
        'SHOW_IS_ALL_BOGUS',
        'SHOW_NOT_STRICT',
        'SHOW_SYNTAX_GUARD',
      ]) {
        expect(rendered.data, contains(marker), reason: marker);
      }
      expect(rendered.data, isNot(contains('HIDE_')));
      expect(rendered.data, isNot(contains('<style')));
      expect(
        find.textContaining('HIDE_', findRichText: true),
        findsNothing,
        reason: '宽容逻辑伪类隐藏正文不得泄漏',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：同消息结构伪类选择器隐藏不泄漏正文', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**CSS_STRUCTURAL**\n\n'
        '<style>'
        '.rows > li:first-child { display: none; }'
        '.rows > li:nth-child(odd) { display: none; }'
        '.mixed > p:nth-of-type(2) { display: none; }'
        '.mixed > span:first-of-type { display: none; }'
        '.not-first > li:not(:first-child) { display: none; }'
        '</style>\n\n'
        '<ul class="rows"><li>HIDE_ROW1</li><li>SHOW_ROW2</li>'
        '<li>HIDE_ROW3</li><li>SHOW_ROW4</li></ul>\n\n'
        '<div class="mixed"><span>HIDE_SPAN1</span><p>SHOW_P1</p>'
        '<span>SHOW_SPAN2</span><p>HIDE_P2</p>'
        '<p>SHOW_P3</p></div>\n\n'
        '<ul class="not-first"><li>SHOW_NOT_FIRST1</li>'
        '<li>HIDE_NOT_FIRST2</li><li>HIDE_NOT_FIRST3</li></ul></content>';
    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-structural-hide-',
    );
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('SHOW_ROW4', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '结构伪类隐藏完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('SHOW_ROW4'));
      for (final marker in [
        'SHOW_ROW2',
        'SHOW_ROW4',
        'SHOW_P1',
        'SHOW_SPAN2',
        'SHOW_P3',
        'SHOW_NOT_FIRST1',
      ]) {
        expect(rendered.data, contains(marker), reason: marker);
      }
      expect(rendered.data, isNot(contains('HIDE_')));
      expect(rendered.data, isNot(contains('<style')));
      expect(
        find.textContaining('HIDE_', findRichText: true),
        findsNothing,
        reason: '结构伪类隐藏正文不得泄漏',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：同消息 nth-child(An+B of S) 隐藏不泄漏正文', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**CSS_NTH_OF**\n\n'
        '<style>'
        '.rows > li:nth-child(2n of .hot) { display: none; }'
        '.mix > p:nth-child(odd of p.a, p.b) { display: none; }'
        '</style>\n\n'
        '<ul class="rows"><li class="hot">SHOW_HOT1</li>'
        '<li>SHOW_COLD</li><li class="hot">HIDE_HOT2</li>'
        '<li class="hot">SHOW_HOT3</li><li class="hot">HIDE_HOT4</li></ul>\n\n'
        '<div class="mix"><p class="a">HIDE_MIX_A1</p>'
        '<span class="a">SHOW_MIX_SPAN</span><p class="b">SHOW_MIX_B2</p>'
        '<p class="a">HIDE_MIX_A3</p><p class="b">SHOW_MIX_B4</p></div>'
        '</content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-nth-of-hide-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('SHOW_MIX_B4', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: 'nth-child of 过滤隐藏完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('SHOW_MIX_B4'));
      for (final marker in [
        'SHOW_HOT1',
        'SHOW_COLD',
        'SHOW_HOT3',
        'SHOW_MIX_SPAN',
        'SHOW_MIX_B2',
        'SHOW_MIX_B4',
      ]) {
        expect(rendered.data, contains(marker), reason: marker);
      }
      expect(rendered.data, isNot(contains('HIDE_')));
      expect(rendered.data, isNot(contains('<style')));
      expect(
        find.textContaining('HIDE_', findRichText: true),
        findsNothing,
        reason: 'nth-child of 隐藏正文不得泄漏',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：同消息 CSS 转义选择器隐藏不泄漏正文', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody = r'''<content>**CSS_ESCAPES**

<style>
.hidden\:block { display: none; }
.hex\31 23 { display: none; }
.hover\:bg-\[red\] { display: none; }
[data-key=foo\:bar] { display: none; }
[data-key="x\:y"] { display: none; }
[data\-role="escaped"] { display: none; }
</style>

<div class="hidden:block">HIDE_ESC_COLON</div>
<div class="hidden">SHOW_ESC_PLAIN</div>
<div class="hex123">HIDE_ESC_HEX</div>
<div class="hover:bg-[red]">HIDE_ESC_ARBITRARY</div>
<div data-key="foo:bar">HIDE_ESC_ATTR_PLAIN</div>
<div data-key="x:y">HIDE_ESC_ATTR_QUOTED</div>
<div data-role="escaped">HIDE_ESC_ATTR_NAME</div></content>''';
    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-css-escape-hide-',
    );
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('SHOW_ESC_PLAIN', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: 'CSS 转义隐藏完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('SHOW_ESC_PLAIN'));
      expect(rendered.data, contains('SHOW_ESC_PLAIN'));
      expect(rendered.data, isNot(contains('HIDE_')));
      expect(rendered.data, isNot(contains('<style')));
      expect(
        find.textContaining('HIDE_', findRichText: true),
        findsNothing,
        reason: 'CSS 转义隐藏正文不得泄漏',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #9 R3：同消息 :open 状态伪类隐藏不泄漏正文', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody = '''<content>**OPEN_PSEUDO**

<style>
details:open > .spoiler { display: none; }
details:not(:open) > .visible { display: none; }
.fake:open > .panel { display: none; }
</style>

<details open><summary>OPEN_SUMMARY</summary>
<div class="spoiler">HIDE_OPEN_SPOILER</div>
<div class="visible">SHOW_OPEN_VISIBLE</div>
</details>
<div class="fake" open><div class="panel">SHOW_FAKE_OPEN</div></div></content>''';
    final tempDir = Directory.systemTemp.createTempSync('stgo-open-pseudo-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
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
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('SHOW_OPEN_VISIBLE', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: ':open 隐藏完成渲染',
      );

      final rendered = tester
          .widgetList<SafeMarkdown>(find.byType(SafeMarkdown))
          .singleWhere((w) => w.data.contains('SHOW_OPEN_VISIBLE'));
      expect(rendered.data, contains('SHOW_OPEN_VISIBLE'));
      expect(rendered.data, contains('SHOW_FAKE_OPEN'));
      expect(rendered.data, isNot(contains('HIDE_')));
      expect(rendered.data, isNot(contains('<style')));
      expect(
        find.textContaining('HIDE_', findRichText: true),
        findsNothing,
        reason: ':open 隐藏正文不得泄漏',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #5：真实 ReaderPage 接入 isolate 渲染并显示清洗后正文', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**ISOLATE_PAGE_OK**</content><div style="display:none">ISOLATE_HIDDEN_LEAK</div>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-isolate-page-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final renderer = IsolateDisplayRenderer(
      jobTimeout: const Duration(seconds: 5),
    );

    try {
      await tester.pumpWidget(
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
          renderer: renderer,
        ),
      );
      await _pumpUntilRealAsync(
        tester,
        () => find
            .textContaining('ISOLATE_PAGE_OK', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: 'isolate 渲染完成并显示正文',
      );
      expect(
        find.textContaining('ISOLATE_HIDDEN_LEAK', findRichText: true),
        findsNothing,
        reason: '隔离渲染结果仍经过安全清洗，不能泄漏隐藏正文',
      );
      expect(client.messages.single.mes, rawBody, reason: '不改写服务器原始正文');
    } finally {
      await renderer.dispose();
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #5：异步渲染失败显示中性错误并可手动重试，不泄漏原始正文', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody = '<content>**RETRY_SECRET_OK**</content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-retry-page-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final renderer = _FailOnceRenderer();

    try {
      await tester.pumpWidget(
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
          renderer: renderer,
        ),
      );
      await _pumpUntil(
        tester,
        () => find.textContaining('渲染超时').evaluate().isNotEmpty,
        reason: '异步渲染超时显示中性错误',
      );
      expect(
        find.textContaining('RETRY_SECRET_OK', findRichText: true),
        findsNothing,
        reason: '失败时不能把未经清洗的原始正文回退给界面',
      );
      expect(
        find.byKey(const ValueKey('reader-render-error-0')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('reader-render-retry-0')));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('RETRY_SECRET_OK', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '手动重试后显示清洗正文',
      );
      expect(renderer.calls, 2);
      expect(
        find.textContaining('RETRY_SECRET_OK', findRichText: true),
        findsOneWidget,
      );
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('Issue #5：隐藏标签变化会取消挂起的旧代渲染并重新渲染', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    const rawBody =
        '<content>**HIDDEN_TAG_UPDATE_OK**<secret>TAG_SECRET</secret></content>';
    final tempDir = Directory.systemTemp.createTempSync('stgo-render-cancel-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _RenderFakeClient()..messages = [_msg(0, false, rawBody)];
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final renderer = _CancelTrackingRenderer();

    try {
      await tester.pumpWidget(
        await _scope(
          client: client,
          repo: repo,
          db: db,
          coordinator: coordinator,
          renderer: renderer,
        ),
      );
      await _pumpUntil(
        tester,
        () =>
            renderer.calls >= 1 &&
            find
                .byKey(const ValueKey('reader-render-pending-0'))
                .evaluate()
                .isNotEmpty,
        reason: '首代异步渲染进入挂起状态',
      );
      expect(
        find.textContaining('TAG_SECRET', findRichText: true),
        findsNothing,
        reason: '旧代渲染挂起时不能显示未清洗的原始正文',
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ReaderPage)),
      );
      await tester.runAsync(
        () =>
            container.read(readerHiddenTagsProvider.notifier).setTags('secret'),
      );
      await _pumpUntil(
        tester,
        () =>
            renderer.calls >= 2 &&
            find
                .textContaining('HIDDEN_TAG_UPDATE_OK', findRichText: true)
                .evaluate()
                .isNotEmpty,
        reason: '隐藏标签变化后新代渲染完成',
      );
      expect(
        renderer.cancelCalls,
        greaterThanOrEqualTo(1),
        reason: '隐藏标签变化必须 cancelAll 旧代请求',
      );
      expect(
        find.textContaining('TAG_SECRET', findRichText: true),
        findsNothing,
        reason: '新额外隐藏标签必须隐藏 secret 正文',
      );
      expect(
        find.textContaining('HIDDEN_TAG_UPDATE_OK', findRichText: true),
        findsOneWidget,
      );
    } finally {
      await renderer.dispose();
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });
}
