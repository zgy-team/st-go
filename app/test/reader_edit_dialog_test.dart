import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/core/session_store.dart';
import 'package:st_go/core/sync_coordinator.dart';
import 'package:st_go/features/reader/reader_page.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

class _EditFakeClient extends SillyTavernClient {
  _EditFakeClient(this.messages) : super(baseUrl: 'https://st.test');

  List<ChatMessage> messages;
  final List<String> actions = [];
  final List<String?> enqueueTexts = [];
  final List<FloorRef?> enqueueRefs = [];
  int observeCalls = 0;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async {
    observeCalls++;
    return const RemoteObserve(
      epoch: 'ep-1',
      serverVersion: '0.1.22',
      recoveryProtocol: 2,
      tagProtocol: 2,
      online: true,
      workerPresence: 'fresh',
      ready: true,
      jobs: [],
      chatVersion: 'v1',
    );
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
    actions.add(action);
    enqueueTexts.add(text);
    enqueueRefs.add(ref);
    return RemoteJob(
      id: 'job-${actions.length}',
      action: action,
      state: RemoteJobStates.queued,
    );
  }

  @override
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) async => messages;

  @override
  Future<Map<String, Object?>> settingsGet() async => const {};
}

ChatMessage _msg(int index, bool isUser, String name, String mes) =>
    ChatMessage(
      index: index,
      name: name,
      isUser: isUser,
      sendDate: '2026-12-26 10:00:$index',
      mes: mes,
      swipeId: 0,
      swipes: [mes],
      raw: {
        'name': name,
        'is_user': isUser,
        'send_date': '2026-12-26 10:00:$index',
        'mes': mes,
        'swipe_id': 0,
        'swipes': [mes],
      },
    );

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  String reason = 'condition',
}) async {
  for (var i = 0; i < 300; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (condition()) return;
  }
  fail('等待超时：$reason');
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  testWidgets('编辑这一楼：提交不依赖 250ms 延时，编辑正文进入待定请求且对话框正常退场', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-edit-dialog-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _EditFakeClient([
      _msg(0, true, '我', '用户消息'),
      _msg(1, false, 'Alice', '<content>助手原始回复</content>'),
    ]);
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(hours: 1),
      backgroundInterval: const Duration(hours: 1),
      queuePollInterval: const Duration(hours: 1),
      repliedPollInterval: const Duration(hours: 1),
    );
    const edited = '改写后的正文\n第二行，保留标点与换行。';

    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDbProvider.overrideWithValue(db),
            repositoryProvider.overrideWithValue(repo),
            syncCoordinatorProvider.overrideWithValue(coordinator),
            initialSessionProvider.overrideWithValue(
              const StoredSession(
                baseUrl: 'https://st.test',
                handle: 'alice',
                client: {'baseUrl': 'https://st.test'},
              ),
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
            .textContaining('助手原始回复', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏正文',
      );
      final observesBeforeEdit = client.observeCalls;

      await tester.longPress(
        find.textContaining('助手原始回复', findRichText: true).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      expect(find.text('编辑这一楼'), findsOneWidget);
      final dialogField = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(dialogField, findsOneWidget);
      await tester.enterText(dialogField, edited);
      await tester.tap(find.widgetWithText(FilledButton, '发送编辑'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      final enqueuesAt120ms = client.enqueueTexts.length;
      final observesAt120ms = client.observeCalls;

      // 旧实现会在对话框 Future 返回后固定 sleep 250ms 才继续，这里应当已经进入
      // 远端确认/入队流程；继续排空旧定时器，保证失败时也不会遗留 pending timer。
      await tester.pump(const Duration(milliseconds: 400));
      await _pumpUntil(
        tester,
        () => client.enqueueTexts.isNotEmpty,
        reason: '编辑动作入队',
      );
      await tester.pumpAndSettle();

      expect(enqueuesAt120ms, 1, reason: '点击发送编辑后应立即核对/入队，而不是额外等待 250ms 退场延时');
      expect(
        observesAt120ms,
        greaterThan(observesBeforeEdit),
        reason: '点击后应立即进入电脑状态确认',
      );
      expect(client.actions, [RemoteActions.edit]);
      expect(client.enqueueTexts.single, edited);
      expect(client.enqueueRefs.single?.index, 1);
      expect(find.text('编辑这一楼'), findsNothing);
      expect(tester.takeException(), isNull, reason: 'controller 应在对话框退场后安全释放');

      final rows = await tester.runAsync(() => repo.listPendingServer());
      expect(rows, isNotNull);
      expect(rows!.single.action, RemoteActions.edit);
      expect(rows.single.text, edited);
      expect(rows.single.ref?.index, 1);
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('编辑这一楼：取消后保留原正文，不产生写请求或残留输入监听器', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-edit-cancel-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _EditFakeClient([
      _msg(0, true, '我', '用户消息'),
      _msg(1, false, 'Alice', '<content>原始回复不应被取消操作改动</content>'),
    ]);
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(hours: 1),
      backgroundInterval: const Duration(hours: 1),
      queuePollInterval: const Duration(hours: 1),
      repliedPollInterval: const Duration(hours: 1),
    );

    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDbProvider.overrideWithValue(db),
            repositoryProvider.overrideWithValue(repo),
            syncCoordinatorProvider.overrideWithValue(coordinator),
            initialSessionProvider.overrideWithValue(
              const StoredSession(
                baseUrl: 'https://st.test',
                handle: 'alice',
                client: {'baseUrl': 'https://st.test'},
              ),
            ),
          ],
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: const ReaderPage(avatar: 'alice.png', chat: 'chat1'),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('原始回复不应被取消操作改动', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏正文',
      );
      final observesBeforeEdit = client.observeCalls;
      await tester.longPress(
        find.textContaining('原始回复不应被取消操作改动', findRichText: true).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      expect(find.text('编辑这一楼'), findsOneWidget);
      final dialogField = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(dialogField, '这次编辑会被取消${'很长' * 80}');
      await tester.pump();
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();

      expect(find.text('编辑这一楼'), findsNothing);
      expect(client.observeCalls, observesBeforeEdit);
      expect(client.actions, isEmpty);
      expect(
        find.textContaining('原始回复不应被取消操作改动', findRichText: true),
        findsOneWidget,
      );
      expect(
        tester.takeException(),
        isNull,
        reason: '取消编辑在 320dp/2x 不应溢出或泄漏 controller',
      );
      final rows = await tester.runAsync(() => repo.listPendingServer());
      expect(rows, isEmpty);
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });
}
