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
import 'package:st_go/core/session_store.dart';
import 'package:st_go/core/sync_coordinator.dart';
import 'package:st_go/features/reader/reader_page.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

class _RenderFakeClient extends SillyTavernClient {
  _RenderFakeClient() : super(baseUrl: 'https://st.test');

  List<ChatMessage> messages = const [];
  Map<String, Object?> settings = const {};
  int settingsCalls = 0;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async =>
      RemoteObserve(
        epoch: 'ep-1',
        serverVersion: '0.1.22',
        online: true,
        workerPresence: 'fresh',
        ready: true,
        jobs: const [],
        chatVersion: 'v1',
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

Future<Widget> _scope({
  required _RenderFakeClient client,
  required StRepository repo,
  required AppDb db,
  required SyncCoordinator coordinator,
  ReaderCacheBudget? budget,
  Key? key,
}) async {
  return ProviderScope(
    key: key,
    overrides: [
      appDbProvider.overrideWithValue(db),
      repositoryProvider.overrideWithValue(repo),
      syncCoordinatorProvider.overrideWithValue(coordinator),
      if (budget != null) readerCacheBudgetProvider.overrideWithValue(budget),
      initialSessionProvider.overrideWithValue(
        StoredSession(
          baseUrl: 'https://st.test',
          handle: 'alice',
          client: {'baseUrl': 'https://st.test'},
        ),
      ),
    ],
    child: const MaterialApp(
      home: ReaderPage(avatar: 'alice.png', chat: 'chat1'),
    ),
  );
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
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

  testWidgets('正文标签可按账号保存并立即重渲染缓存', (tester) async {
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
        final saved = await db.loadKv('setting|reader_tags', account: 'alice');
        expect(saved?.value, ['main']);
        final other = await db.loadKv('setting|reader_tags', account: 'bob');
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
}
