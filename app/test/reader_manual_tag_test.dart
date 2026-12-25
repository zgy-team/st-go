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

  String tagStatus = 'ready';
  int tagProtocol = 2;
  int observeCalls = 0;
  int enqueueCalls = 0;
  String? enqueuedAction;
  FloorRef? enqueuedRef;
  String? enqueuedText;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async {
    observeCalls++;
    return RemoteObserve(
      epoch: 'ep-1',
      serverVersion: '0.1.22',
      online: true,
      workerPresence: 'fresh',
      ready: true,
      tagProtocol: tagProtocol,
      tagStatus: tagStatus,
      chatVersion: 'v1',
    );
  }

  @override
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) async => [
    ChatMessage(
      index: 0,
      name: 'Alice',
      isUser: false,
      sendDate: '2026-12-25 10:00:00',
      mes: '<content>初始文字</content>',
      swipeId: 0,
      swipes: const ['<content>初始文字</content>'],
      raw: {
        'name': 'Alice',
        'is_user': false,
        'send_date': '2026-12-25 10:00:00',
        'mes': '<content>初始文字</content>',
        'swipe_id': 0,
        'swipes': ['<content>初始文字</content>'],
      },
    ),
  ];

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
    enqueuedAction = action;
    enqueuedRef = ref;
    enqueuedText = text;
    return RemoteJob(
      id: requestId,
      action: action,
      state: RemoteJobStates.queued,
      created: 1,
      updated: 1,
    );
  }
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

Future<void> _withReader(
  WidgetTester tester,
  _FakeClient client,
  Future<void> Function(StRepository repo) body,
) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  databaseFactory = databaseFactoryFfiNoIsolate;

  final tempDir = Directory.systemTemp.createTempSync('stgo-reader-tag-');
  late AppDb db;
  await tester.runAsync(() async {
    db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
  });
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
      () =>
          find.textContaining('初始文字', findRichText: true).evaluate().isNotEmpty,
      reason: '首屏快照',
    );
    await body(repo);
  } finally {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    coordinator.dispose();
    client.close();
    await tester.runAsync(() => db.close());
    tempDir.deleteSync(recursive: true);
  }
}

Future<void> _openAssistantMenu(WidgetTester tester, _FakeClient client) async {
  final before = client.observeCalls;
  await _pumpUntil(
    tester,
    () => client.observeCalls > before,
    reason: '新一轮 observe',
  );
  await tester.pump(const Duration(milliseconds: 40));
  await tester.longPress(find.textContaining('初始文字', findRichText: true).first);
  await tester.pumpAndSettle();
  expect(find.text('柏宝绘 tag'), findsWidgets);
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  testWidgets('长按助手楼 → 柏宝绘手动 tag → 确认后只入队一次 tag 请求', (tester) async {
    final client = _FakeClient();
    await _withReader(tester, client, (repo) async {
      await _openAssistantMenu(tester, client);

      await tester.tap(find.text('柏宝绘 tag').first);
      await tester.pumpAndSettle();
      expect(find.text('柏宝绘手动 tag'), findsOneWidget);
      expect(find.textContaining('不自动出图'), findsOneWidget);
      expect(client.enqueueCalls, 0, reason: '弹窗未确认前不入队');

      await tester.tap(find.text('确认生成'));
      await _pumpUntil(
        tester,
        () => client.enqueueCalls == 1,
        reason: 'tag 请求入队',
      );
      expect(client.enqueuedAction, RemoteActions.tag);
      expect(client.enqueuedRef, isNotNull);
      expect(client.enqueuedRef!.index, 0);
      expect(client.enqueuedRef!.isUser, isFalse);
      expect(client.enqueuedText, anyOf(isNull, isEmpty));

      // 未确认的 tag 任务不能自动重发；持续轮询后仍只有一次入队。
      await tester.pump(const Duration(milliseconds: 180));
      expect(client.enqueueCalls, 1);
    });
  });

  testWidgets('柏宝绘能力未就绪：tag 入口禁用并显示原因，不发起请求', (tester) async {
    final client = _FakeClient()..tagStatus = 'TAG_PLUGIN_MISSING';
    await _withReader(tester, client, (repo) async {
      await _openAssistantMenu(tester, client);
      final missing = tester.widget<ListTile>(
        find.widgetWithText(ListTile, '柏宝绘 tag'),
      );
      expect(missing.enabled, isFalse);
      expect(missing.subtitle, isNotNull);
      expect(find.textContaining('没有加载柏宝绘'), findsOneWidget);

      // 点禁用入口不会关闭弹层/发起请求。
      await tester.tap(find.text('柏宝绘 tag').first, warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 50));
      expect(client.enqueueCalls, 0);
      expect(find.text('柏宝绘手动 tag'), findsNothing);

      // 关闭弹层，切到旧版协议：仍只禁用 tag。
      await tester.tapAt(const Offset(8, 8));
      await tester.pumpAndSettle();
      expect(find.text('柏宝绘 tag'), findsNothing);

      client
        ..tagProtocol = 1
        ..tagStatus = 'ready';
      await _openAssistantMenu(tester, client);
      final old = tester.widget<ListTile>(
        find.widgetWithText(ListTile, '柏宝绘 tag'),
      );
      expect(old.enabled, isFalse);
      expect(find.textContaining('协议版本'), findsOneWidget);
      expect(client.enqueueCalls, 0);
    });
  });
}
