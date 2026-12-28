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

const _target = RemoteTarget(avatar: 'alice.png', chat: 'chat1');
const _requestId = 'req-existing-reader';

class _PendingReaderClient extends SillyTavernClient {
  _PendingReaderClient() : super(baseUrl: 'http://127.0.0.1:1');

  int enqueueCalls = 0;
  int observeCalls = 0;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async {
    observeCalls++;
    return RemoteObserve(
      epoch: 'ep-1',
      serverVersion: '0.1.22',
      online: true,
      workerPresence: 'fresh',
      ready: true,
      chatVersion: 'v1',
      jobs: [
        RemoteJob(
          id: _requestId,
          action: RemoteActions.send,
          state: RemoteJobStates.queued,
          created: 1,
          updated: 1,
        ),
      ],
    );
  }

  @override
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) async => _messages();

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
    throw StateError('已有待定任务时不得重复发送');
  }
}

List<ChatMessage> _messages() => [
  for (var i = 0; i < 6; i++)
    ChatMessage(
      index: i,
      name: i.isEven ? 'Alice' : 'You',
      isUser: i.isOdd,
      sendDate: '2026-12-25 10:00:0$i',
      mes: '<content>聊天正文 $i</content>',
      swipeId: 0,
      swipes: ['<content>聊天正文 $i</content>'],
      raw: {
        'name': i.isEven ? 'Alice' : 'You',
        'is_user': i.isOdd,
        'send_date': '2026-12-25 10:00:0$i',
        'mes': '<content>聊天正文 $i</content>',
        'swipe_id': 0,
        'swipes': ['<content>聊天正文 $i</content>'],
      },
    ),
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

void main() {
  setUpAll(sqfliteFfiInit);

  testWidgets('绑定已有待定任务的协调器时，阅读器恢复占用提示并阻止重复发送', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;
    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-pending-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _PendingReaderClient();
    final repo = StRepository(client: client, db: db, account: 'alice');
    final now = DateTime.now().millisecondsSinceEpoch;
    final pending = PendingRequest(
      requestId: _requestId,
      target: _target,
      action: RemoteActions.send,
      epoch: 'ep-1',
      state: PendingRequestState.sent,
      job: RemoteJob(
        id: _requestId,
        action: RemoteActions.send,
        state: RemoteJobStates.queued,
        created: 1,
        updated: 1,
      ),
      text: '之前从电脑页发出的消息',
      account: 'alice',
      serverVersion: '0.1.22',
      createdAt: now,
      updatedAt: now,
    );
    await tester.runAsync(() => db.savePending(repo.baseUrl, 'alice', pending));
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(seconds: 30),
      backgroundInterval: const Duration(seconds: 30),
      queuePollInterval: const Duration(seconds: 30),
      repliedPollInterval: const Duration(seconds: 30),
    );
    try {
      // 模拟电脑页已登记并正在核对任务，然后才进入同一聊天的阅读器。
      coordinator.trackPending(pending);
      await _pumpUntil(
        tester,
        () => coordinator.pendingFor(_target) != null,
        reason: '协调器已登记待定任务',
      );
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
        () => find.textContaining('聊天正文').evaluate().isNotEmpty,
        reason: '阅读器展示聊天正文',
      );
      expect(find.text('发送：排队中'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '不应重复发送');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pump();
      expect(find.textContaining('上一条请求还没有确认结果'), findsOneWidget);
      expect(client.enqueueCalls, 0);
      expect(coordinator.pendingFor(_target)?.requestId, _requestId);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });
}
