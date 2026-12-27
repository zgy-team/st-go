import 'dart:async';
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
import 'package:st_go/features/remote/remote_page.dart';
import 'package:st_go/features/remote/remote_status.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

const _target = RemoteTarget(avatar: 'alice.png', chat: 'chat1');

class _RaceClient extends SillyTavernClient {
  _RaceClient() : super(baseUrl: 'http://127.0.0.1:1');

  RemoteObserve observe = _obs();
  Future<RemoteObserve>? gate;
  int observeCompleted = 0;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async {
    final held = gate;
    if (held != null) {
      gate = null;
      final result = await held;
      observeCompleted++;
      return result;
    }
    observeCompleted++;
    return observe;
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
  }) async => RemoteJob(
    id: requestId,
    action: action,
    state: RemoteJobStates.queued,
    created: 1,
    updated: 1,
  );

  @override
  Future<RemoteJob?> remoteRecoveryStatus({
    required RemoteTarget target,
    required String epoch,
    required String requestId,
  }) async {
    for (final job in observe.jobs) {
      if (job.id == requestId) return job;
    }
    return null;
  }
}

class _DelayedPendingRepo extends StRepository {
  _DelayedPendingRepo({
    required super.client,
    required super.db,
    required super.account,
  });

  bool _delayNextLoad = false;
  bool loadPaused = false;
  Completer<void>? _loadGate;

  void pauseNextLoad() {
    _delayNextLoad = true;
    loadPaused = false;
    _loadGate = Completer<void>();
  }

  void releasePausedLoad() {
    final gate = _loadGate;
    if (gate != null && !gate.isCompleted) gate.complete();
  }

  @override
  Future<List<PendingRequest>> listPendingServer({int limit = 50}) async {
    if (!_delayNextLoad) return super.listPendingServer(limit: limit);
    _delayNextLoad = false;
    // 查询快照在等待前取得，模拟“旧列表已经读完、晚于核对结果才返回界面”。
    final rows = await super.listPendingServer(limit: limit);
    loadPaused = true;
    await _loadGate!.future;
    return rows;
  }
}

RemoteObserve _obs({List<RemoteJob> jobs = const []}) => RemoteObserve(
  epoch: 'ep-1',
  serverVersion: '0.1.22',
  online: true,
  workerPresence: 'fresh',
  ready: true,
  chatVersion: 'v1',
  jobs: jobs,
);

RemoteJob _job(String requestId, String state, {int updated = 1}) => RemoteJob(
  id: requestId,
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

class _Harness {
  _Harness({
    required this.client,
    required this.repo,
    required this.db,
    required this.coordinator,
    required this.container,
    required this.tempDir,
    required this.pending,
  });

  final _RaceClient client;
  final _DelayedPendingRepo repo;
  final AppDb db;
  final SyncCoordinator coordinator;
  final ProviderContainer container;
  final Directory tempDir;
  final PendingRequest pending;

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    coordinator.dispose();
    client.close();
    await tester.runAsync(() => db.close());
    tempDir.deleteSync(recursive: true);
  }
}

Future<_Harness> _pumpRemotePageWithPending(
  WidgetTester tester, {
  RemoteTarget pendingTarget = _target,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  databaseFactory = databaseFactoryFfiNoIsolate;

  final tempDir = Directory.systemTemp.createTempSync(
    'stgo-remote-pending-race-',
  );
  late AppDb db;
  await tester.runAsync(() async {
    db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
  });
  final client = _RaceClient();
  final repo = _DelayedPendingRepo(client: client, db: db, account: 'alice');
  final now = DateTime.now().millisecondsSinceEpoch;
  final pending = PendingRequest(
    requestId: 'req-stale-pending',
    target: pendingTarget,
    action: RemoteActions.send,
    epoch: 'ep-1',
    state: PendingRequestState.unconfirmed,
    text: '断线前发出的请求',
    account: 'alice',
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
  final container = ProviderContainer(
    overrides: [
      repositoryProvider.overrideWithValue(repo),
      syncCoordinatorProvider.overrideWithValue(coordinator),
    ],
  );
  container.read(remoteTargetProvider.notifier).select(_target);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        navigatorObservers: [remoteRouteObserver],
        home: const RemotePage(),
      ),
    ),
  );
  await _pumpUntil(
    tester,
    () => find.text('电脑已就绪').evaluate().isNotEmpty,
    reason: '首次 observe 就绪',
  );
  await _pumpUntil(
    tester,
    () => find.text('待确认请求（1）').evaluate().isNotEmpty,
    reason: '首次列出待确认请求',
  );
  return _Harness(
    client: client,
    repo: repo,
    db: db,
    coordinator: coordinator,
    container: container,
    tempDir: tempDir,
    pending: pending,
  );
}

void main() {
  setUpAll(sqfliteFfiInit);

  testWidgets('核对前发出的旧待确认列表晚到，不得把已解决请求重新显示', (tester) async {
    final h = await _pumpRemotePageWithPending(tester);
    try {
      final reconcileGate = Completer<RemoteObserve>();
      h.client.gate = reconcileGate.future;

      // 真实入口 1：点「核对」，停在等待电脑状态返回的窗口内。
      await tester.tap(find.widgetWithText(TextButton, '核对'));
      await tester.pump();
      expect(h.client.gate, isNull, reason: '核对请求已取走门闩');

      // 核对未完成时点顶部「刷新」，协调器的 observe 会立即返回一个仍在排队
      // 的任务，使这次刷新结束时发出的旧列表读取停在返回前。
      h.repo.pauseNextLoad();
      h.client.observe = _obs(
        jobs: [_job(h.pending.requestId, RemoteJobStates.queued)],
      );
      await tester.tap(find.byTooltip('刷新'));
      await _pumpUntil(
        tester,
        () => h.repo.loadPaused,
        reason: '刷新结束后的旧列表查询已取得快照并挂起',
      );

      // 放行「核对」：电脑确认任务已完成，页面应移除这条请求。
      final doneObserve = _obs(
        jobs: [_job(h.pending.requestId, RemoteJobStates.done, updated: 2)],
      );
      h.client.observe = doneObserve;
      reconcileGate.complete(doneObserve);
      await _pumpUntil(
        tester,
        () => find.text('待确认请求（1）').evaluate().isEmpty,
        reason: '核对为终态后待确认卡片消失',
      );
      final rows = await tester.runAsync(() => h.repo.listPendingServer());
      expect(rows, hasLength(1));
      expect(rows!.single.state, PendingRequestState.sent);
      expect(rows.single.job?.state, RemoteJobStates.done);
      expect(pendingNeedsAttention(rows.single), isFalse);

      // 放行旧列表：旧代码会把它重新塞回 _pendingRows。
      h.repo.releasePausedLoad();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        find.text('待确认请求（1）'),
        findsNothing,
        reason: '迟到的旧待确认列表不得覆盖已经核对掉的终态请求',
      );
      expect(find.text('核对'), findsNothing);
      expect(tester.takeException(), isNull);

      // 丢弃旧列表后，之后新产生的待确认请求仍能正常出现在列表里。
      final second = PendingRequest(
        requestId: 'req-newer-pending',
        target: _target,
        action: RemoteActions.send,
        epoch: 'ep-1',
        state: PendingRequestState.unconfirmed,
        text: '后来的请求',
        account: 'alice',
        createdAt: h.pending.createdAt + 1,
        updatedAt: h.pending.updatedAt + 1,
      );
      await tester.runAsync(
        () => h.db.savePending(h.repo.baseUrl, 'alice', second),
      );
      await tester.tap(find.byTooltip('刷新'));
      await _pumpUntil(
        tester,
        () => find.text('待确认请求（1）').evaluate().isNotEmpty,
        reason: '新的待确认请求仍可正常列出',
      );
      expect(tester.takeException(), isNull);
    } finally {
      h.repo.releasePausedLoad();
      await h.dispose(tester);
    }
  });

  testWidgets('核对非当前观察目标的旧列表晚到，也不得重新显示已解决请求', (tester) async {
    const otherTarget = RemoteTarget(avatar: 'bob.png', chat: 'chat9');
    final h = await _pumpRemotePageWithPending(
      tester,
      pendingTarget: otherTarget,
    );
    try {
      final reconcileGate = Completer<RemoteObserve>();
      h.client.gate = reconcileGate.future;
      await tester.tap(find.widgetWithText(TextButton, '核对'));
      await tester.pump();
      expect(h.client.gate, isNull);

      // 与第一个场景相同，核对期间刷新触发了一次 pending 列表读取并挂起。
      h.repo.pauseNextLoad();
      h.client.observe = _obs(
        jobs: [_job(h.pending.requestId, RemoteJobStates.queued)],
      );
      await tester.tap(find.byTooltip('刷新'));
      await _pumpUntil(
        tester,
        () => h.repo.loadPaused,
        reason: '刷新结束后的旧列表查询已取得快照并挂起',
      );

      final doneObserve = _obs(
        jobs: [_job(h.pending.requestId, RemoteJobStates.done, updated: 2)],
      );
      h.client.observe = doneObserve;
      reconcileGate.complete(doneObserve);
      await _pumpUntil(
        tester,
        () => find.text('待确认请求（1）').evaluate().isEmpty,
        reason: '核对为终态后待确认卡片消失',
      );

      // 这个请求不属于当前观察目标，协调器不会发 SyncPendingEvent；
      // 页面必须自己在本地核对成功时让旧读取失效。
      h.repo.releasePausedLoad();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        find.text('待确认请求（1）'),
        findsNothing,
        reason: '非当前目标的迟到旧列表不得覆盖核对结果',
      );
      expect(tester.takeException(), isNull);
    } finally {
      h.repo.releasePausedLoad();
      await h.dispose(tester);
    }
  });

  testWidgets('迟到的旧核对结果不得覆盖已经登记的新待办任务', (tester) async {
    final h = await _pumpRemotePageWithPending(tester);
    try {
      final reconcileGate = Completer<RemoteObserve>();
      h.client.gate = reconcileGate.future;
      await tester.tap(find.widgetWithText(TextButton, '核对'));
      await tester.pump();
      expect(h.client.gate, isNull, reason: '手动核对的 observe 已挂起');

      // 协调器自动核对把旧任务推进到 done；电脑页卡片随之消失。
      final oldDone = _obs(
        jobs: [_job(h.pending.requestId, RemoteJobStates.done, updated: 2)],
      );
      h.client.observe = oldDone;
      await tester.tap(find.byTooltip('刷新'));
      await _pumpUntil(
        tester,
        () =>
            h.coordinator.pendingFor(_target)?.job?.state ==
                RemoteJobStates.done &&
            find.text('待确认请求（1）').evaluate().isEmpty,
        reason: '协调器已自动确认旧任务终态',
      );

      // 发送新任务并登记到协调器；在途的手动核对此时仍拿到旧 observe。
      late PendingRequest newer;
      await tester.runAsync(() async {
        newer = await h.repo.sendPending(
          target: _target,
          text: '新的待办请求',
          epoch: 'ep-1',
          serverVersion: '0.1.22',
        );
      });
      final newerJob = _job(
        newer.requestId,
        RemoteJobStates.queued,
        updated: 3,
      );
      h.client.observe = _obs(
        jobs: [
          _job(h.pending.requestId, RemoteJobStates.done, updated: 2),
          newerJob,
        ],
      );
      h.coordinator.trackPending(newer);
      await tester.pump();
      expect(h.coordinator.pendingFor(_target)?.requestId, newer.requestId);
      expect(h.coordinator.hasPendingWork, isTrue);

      // 放行更早发出的手动核对：它返回旧任务的旧回执（甚至时间戳更旧）。
      final beforeRelease = h.client.observeCompleted;
      reconcileGate.complete(
        _obs(
          jobs: [_job(h.pending.requestId, RemoteJobStates.done, updated: 1)],
        ),
      );
      await _pumpUntil(
        tester,
        () => h.client.observeCompleted > beforeRelease,
        reason: '旧手动 observe 已返回',
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();

      expect(
        h.coordinator.pendingFor(_target)?.requestId,
        newer.requestId,
        reason: '迟到的旧核对结果不能把协调器当前任务换回已完成的旧任务',
      );
      expect(
        h.coordinator.pendingFor(_target)?.job?.state,
        RemoteJobStates.queued,
      );
      expect(h.coordinator.hasPendingWork, isTrue);
      final rows = await tester.runAsync(() => h.repo.listPendingServer());
      final oldRow = rows!.singleWhere(
        (r) => r.requestId == h.pending.requestId,
      );
      final newRow = rows.singleWhere((r) => r.requestId == newer.requestId);
      expect(oldRow.job?.state, RemoteJobStates.done);
      expect(oldRow.job?.updated, 2);
      expect(newRow.state, PendingRequestState.sent);
      expect(newRow.job?.state, RemoteJobStates.queued);
      expect(tester.takeException(), isNull);
    } finally {
      await h.dispose(tester);
    }
  });

  testWidgets('无法自动核对的发送需确认后解除本地占用，取消则不变', (tester) async {
    final h = await _pumpRemotePageWithPending(tester);
    try {
      await tester.tap(find.widgetWithText(TextButton, '核对'));
      await _pumpUntil(
        tester,
        () => find.text('解除占用').evaluate().isNotEmpty,
        reason: '查无回执转人工核对',
      );
      expect(find.text('重新核对'), findsOneWidget);
      expect(find.textContaining('不会自动重发'), findsWidgets);

      await tester.tap(find.widgetWithText(TextButton, '解除占用'));
      await tester.pumpAndSettle();
      expect(find.text('解除本地占用？'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(find.text('待确认请求（1）'), findsOneWidget);
      var rows = await tester.runAsync(() => h.repo.listPendingServer());
      expect(rows!.single.state, PendingRequestState.unknown);

      await tester.tap(find.widgetWithText(TextButton, '解除占用'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '已确认，解除'));
      await _pumpUntil(
        tester,
        () => find.text('待确认请求（1）').evaluate().isEmpty,
        reason: '确认解除后卡片消失',
      );
      rows = await tester.runAsync(() => h.repo.listPendingServer());
      expect(rows, hasLength(1));
      expect(rows!.single.state, PendingRequestState.acknowledged);
      expect(rows.single.error, 'QUEUE_EXPIRED');
      expect(StRepository.blocksNewRequest(rows.single), isFalse);
      expect(StRepository.needsLiveReconcile(rows.single), isFalse);
      expect(tester.takeException(), isNull);
    } finally {
      await h.dispose(tester);
    }
  });
}
