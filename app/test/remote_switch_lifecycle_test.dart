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
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

const _target = RemoteTarget(avatar: 'alice.png', chat: 'chat1');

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

class _SwitchClient extends SillyTavernClient {
  _SwitchClient() : super(baseUrl: 'http://127.0.0.1:1');

  int enqueueCalls = 0;
  String? requestId;
  String? lastEpoch;
  String observeEpoch = 'ep-1';
  bool jobDone = false;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async {
    return RemoteObserve(
      epoch: observeEpoch,
      serverVersion: '0.1.22',
      online: true,
      workerPresence: 'fresh',
      ready: true,
      canSwitch: true,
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
    enqueueCalls++;
    this.requestId = requestId;
    lastEpoch = epoch;
    return RemoteJob(
      id: requestId,
      action: action,
      state: RemoteJobStates.queued,
      created: 1,
      updated: 1,
    );
  }

  @override
  Future<RemoteJob?> remoteRecoveryStatus({
    required RemoteTarget target,
    required String epoch,
    required String requestId,
  }) async {
    if (requestId != this.requestId) return null;
    return RemoteJob(
      id: requestId,
      action: RemoteActions.switchChat,
      state: jobDone ? RemoteJobStates.done : RemoteJobStates.queued,
      created: 1,
      updated: jobDone ? 2 : 1,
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

class _Harness {
  _Harness({
    required this.client,
    required this.db,
    required this.repo,
    required this.coordinator,
    required this.container,
    required this.tempDir,
  });

  final _SwitchClient client;
  final AppDb db;
  final StRepository repo;
  final SyncCoordinator coordinator;
  final ProviderContainer container;
  final Directory tempDir;

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    // 让仍在等待 400ms 回执的旧切换任务走完 finally，再清测试资源。
    await tester.pump(const Duration(milliseconds: 700));
    container.dispose();
    coordinator.dispose();
    client.close();
    await tester.runAsync(() => db.close());
    tempDir.deleteSync(recursive: true);
  }
}

Future<_Harness> _pumpRemotePage(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  databaseFactory = databaseFactoryFfiNoIsolate;

  final tempDir = Directory.systemTemp.createTempSync('stgo-remote-switch-');
  late AppDb db;
  await tester.runAsync(() async {
    db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
  });
  final client = _SwitchClient();
  final repo = StRepository(client: client, db: db, account: 'alice');
  final coordinator = SyncCoordinator(
    repo: repo,
    idleInterval: const Duration(seconds: 30),
    backgroundInterval: const Duration(seconds: 30),
    queuePollInterval: const Duration(milliseconds: 10),
    repliedPollInterval: const Duration(milliseconds: 10),
  );
  final container = ProviderContainer(
    overrides: [
      repositoryProvider.overrideWith((ref) => ref.watch(_activeRepoProvider)),
      syncCoordinatorProvider.overrideWith(
        (ref) => ref.watch(_activeCoordinatorProvider),
      ),
      charactersProvider.overrideWith(
        (ref) async => const [
          CharacterCard(avatar: 'alice.png', name: 'Alice', chat: 'chat1'),
        ],
      ),
      characterChatsProvider.overrideWith(
        (ref, avatar) async => const [
          ChatSummary(fileId: 'chat1', fileName: 'chat1.jsonl', chatItems: 2),
          ChatSummary(fileId: 'chat2', fileName: 'chat2.jsonl', chatItems: 3),
        ],
      ),
    ],
  );
  container.read(_activeRepoProvider.notifier).select(repo);
  container.read(_activeCoordinatorProvider.notifier).select(coordinator);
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
  return _Harness(
    client: client,
    db: db,
    repo: repo,
    coordinator: coordinator,
    container: container,
    tempDir: tempDir,
  );
}

/// 走真实入口发起一次切换聊天，停在等待回执的 400ms 窗口内。
Future<void> _startSwitchToChat2(WidgetTester tester, _Harness h) async {
  await tester.tap(find.text('换一条聊天'));
  await _pumpUntil(
    tester,
    () => find.text('切到哪条聊天？').evaluate().isNotEmpty,
    reason: '打开切换聊天面板',
  );
  await tester.pump(const Duration(milliseconds: 350));
  await _pumpUntil(
    tester,
    () => find.text('chat2').evaluate().isNotEmpty,
    reason: '聊天列表加载',
  );
  await tester.tap(find.text('chat2'));
  await _pumpUntil(
    tester,
    () => find.text('切换电脑聊天').evaluate().isNotEmpty,
    reason: '打开切换确认弹窗',
  );
  await tester.pump(const Duration(milliseconds: 250));
  await tester.tap(find.widgetWithText(FilledButton, '切换'));
  await _pumpUntil(tester, () => h.client.enqueueCalls == 1, reason: '切聊天已入队');
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  testWidgets('等待切聊天回执时改换目标，旧任务不得弹旧提示或改动新选择', (tester) async {
    final h = await _pumpRemotePage(tester);
    try {
      await _startSwitchToChat2(tester, h);

      // 真实入口：等待电脑切聊期间用户点「更换目标」回到目标选择器。
      await tester.tap(find.byTooltip('更换目标'));
      await _pumpUntil(
        tester,
        () => find.text('选择要观察的聊天目标').evaluate().isNotEmpty,
        reason: '回到目标选择器',
      );
      expect(h.container.read(remoteTargetProvider), isNull);

      // 越过旧任务 400ms 的等待窗口；旧代码会在选择器上弹「稍后看队列」。
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(h.container.read(remoteTargetProvider), isNull);
      expect(find.text('选择要观察的聊天目标'), findsOneWidget);
      expect(find.textContaining('稍后看队列'), findsNothing);
      expect(find.textContaining('电脑已切到 chat2'), findsNothing);
      expect(h.client.enqueueCalls, 1);
      expect(tester.takeException(), isNull);

      // 旧任务收尾后新目标的选择入口仍然可用，切聊按钮不会被旧忙碌态卡住。
      await tester.tap(find.text('Alice'));
      await _pumpUntil(
        tester,
        () => find.text('chat1').evaluate().isNotEmpty,
        reason: '打开角色的聊天列表',
      );
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('chat1').last);
      await _pumpUntil(
        tester,
        () => find.text('目标：chat1').evaluate().isNotEmpty,
        reason: '选中新目标',
      );
      await _pumpUntil(
        tester,
        () => find.text('电脑已就绪').evaluate().isNotEmpty,
        reason: '新目标就绪',
      );
      expect(find.text('换一条聊天'), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '换一条聊天'))
            .onPressed,
        isNotNull,
      );
    } finally {
      await h.dispose(tester);
    }
  });

  testWidgets('等待切聊天回执时页面销毁，收尾不得使用已销毁 ref 抛异常', (tester) async {
    final h = await _pumpRemotePage(tester);
    try {
      await _startSwitchToChat2(tester, h);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      // 旧代码在这里的 finally 会对已销毁的 ConsumerState 调 _loadPending/ref.read。
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(tester.takeException(), isNull);
    } finally {
      await h.dispose(tester);
    }
  });

  testWidgets('确认切聊天弹窗期间账号切换，旧请求不得入队到旧仓库', (tester) async {
    final h = await _pumpRemotePage(tester);
    final nextClient = _SwitchClient();
    final nextRepo = StRepository(client: nextClient, db: h.db, account: 'bob');
    final nextCoordinator = SyncCoordinator(
      repo: nextRepo,
      idleInterval: const Duration(seconds: 30),
      backgroundInterval: const Duration(seconds: 30),
      queuePollInterval: const Duration(milliseconds: 10),
      repliedPollInterval: const Duration(milliseconds: 10),
    );
    try {
      // 走到确认弹窗，但先不点「切换」。
      await tester.tap(find.text('换一条聊天'));
      await _pumpUntil(
        tester,
        () => find.text('切到哪条聊天？').evaluate().isNotEmpty,
        reason: '打开切换聊天面板',
      );
      await tester.pump(const Duration(milliseconds: 350));
      await _pumpUntil(
        tester,
        () => find.text('chat2').evaluate().isNotEmpty,
        reason: '聊天列表加载',
      );
      await tester.tap(find.text('chat2'));
      await _pumpUntil(
        tester,
        () => find.text('切换电脑聊天').evaluate().isNotEmpty,
        reason: '打开切换确认弹窗',
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(h.client.enqueueCalls, 0);

      // 弹窗打开期间账号/仓库/协调器切换（头像页或会话过期重建）。
      h.container.read(_activeRepoProvider.notifier).select(nextRepo);
      h.container
          .read(_activeCoordinatorProvider.notifier)
          .select(nextCoordinator);
      await tester.pump();
      expect(find.text('切换电脑聊天'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, '切换'));
      await tester.pump();
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }

      expect(h.client.enqueueCalls, 0, reason: '旧账号仓库不得收到旧切聊请求');
      expect(nextClient.enqueueCalls, 0, reason: '新账号也不应收到旧弹窗确认的请求');
      final pending = await tester.runAsync(() => h.repo.listPendingServer());
      expect(pending, isEmpty);
      expect(nextCoordinator.pendingFor(_target), isNull);
      expect(h.coordinator.pendingFor(_target), isNull);
      expect(tester.takeException(), isNull);
    } finally {
      await h.dispose(tester);
      nextCoordinator.dispose();
      nextClient.close();
    }
  });

  testWidgets('确认切聊天弹窗期间 observe 更新，入队使用最新 epoch', (tester) async {
    final h = await _pumpRemotePage(tester);
    try {
      // 走到确认弹窗，但先不点「切换」。
      await tester.tap(find.text('换一条聊天'));
      await _pumpUntil(
        tester,
        () => find.text('切到哪条聊天？').evaluate().isNotEmpty,
        reason: '打开切换聊天面板',
      );
      await tester.pump(const Duration(milliseconds: 350));
      await _pumpUntil(
        tester,
        () => find.text('chat2').evaluate().isNotEmpty,
        reason: '聊天列表加载',
      );
      await tester.tap(find.text('chat2'));
      await _pumpUntil(
        tester,
        () => find.text('切换电脑聊天').evaluate().isNotEmpty,
        reason: '打开切换确认弹窗',
      );
      await tester.pump(const Duration(milliseconds: 250));

      // 弹窗打开期间电脑端 epoch 前进（插件重启/状态刷新），当前 observe 更新。
      h.client.observeEpoch = 'ep-2';
      await tester.runAsync(() => h.coordinator.refreshNow(_target));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));

      await tester.tap(find.widgetWithText(FilledButton, '切换'));
      await _pumpUntil(
        tester,
        () => h.client.enqueueCalls == 1,
        reason: '切聊天已入队',
      );
      expect(h.client.lastEpoch, 'ep-2');
      expect(tester.takeException(), isNull);
    } finally {
      await h.dispose(tester);
    }
  });
}
