import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/network_status.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/core/sync_coordinator.dart';
import 'package:st_protocol/st_protocol.dart';

const _target = RemoteTarget(avatar: 'alice.png', chat: 'chat1');
const _other = RemoteTarget(avatar: 'alice.png', chat: 'chat2');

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
  Future<RemoteJob?> Function({
    required RemoteTarget target,
    required String epoch,
    required String requestId,
  })?
  onRecovery;

  int observeCalls = 0;
  int chatCalls = 0;
  int enqueueCalls = 0;
  int recoveryCalls = 0;
  int activeObserves = 0;
  int maxActiveObserves = 0;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async {
    observeCalls++;
    activeObserves++;
    if (activeObserves > maxActiveObserves) maxActiveObserves = activeObserves;
    try {
      final f = onObserve;
      if (f == null) return _obs(chatVersion: 'v0');
      return await f(target);
    } finally {
      activeObserves--;
    }
  }

  @override
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) {
    chatCalls++;
    final f = onChat;
    if (f == null) return Future.value(_msgs(const ['默认']));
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
  }) {
    enqueueCalls++;
    final f = onEnqueue;
    if (f == null) {
      return Future.value(
        RemoteJob(
          id: requestId,
          action: action,
          state: RemoteJobStates.queued,
          created: 1,
          updated: 1,
        ),
      );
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

  @override
  Future<RemoteJob?> remoteRecoveryStatus({
    required RemoteTarget target,
    required String epoch,
    required String requestId,
  }) {
    recoveryCalls++;
    final f = onRecovery;
    if (f == null) return Future.value(null);
    return f(target: target, epoch: epoch, requestId: requestId);
  }
}

class _KeepAlive {
  int acquire = 0;
  int touch = 0;
  int release = 0;
  String labelText = 'ST-Go：alice.png';
  final List<String> texts = [];

  SyncKeepAliveHooks get hooks => SyncKeepAliveHooks(
    acquire: (text, {String avatar = '', String chat = ''}) async {
      acquire++;
      texts.add(text);
    },
    touch: () => touch++,
    release: () async {
      release++;
    },
    label: (t) => labelText,
  );
}

class _FakeNetwork implements NetworkStatusSource {
  _FakeNetwork({this.online = true});

  bool online;
  final _changes = StreamController<bool>.broadcast();
  int currentCalls = 0;
  Future<bool> Function()? onCurrent;

  @override
  Future<bool> current() async {
    currentCalls++;
    final probe = onCurrent;
    if (probe != null) return probe();
    return online;
  }

  @override
  Stream<bool> get changes => _changes.stream;

  void set(bool value) {
    online = value;
    _changes.add(value);
  }

  Future<void> close() => _changes.close();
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
  String swipeSuffix = '',
}) => [
  for (var i = 0; i < texts.length; i++)
    ChatMessage(
      index: i,
      name: i.isEven ? 'Alice' : 'You',
      isUser: i.isOdd,
      sendDate: '2026-12-25 10:00:$i$swipeSuffix',
      mes: texts[i],
      swipeId: 0,
      swipes: [texts[i]],
      raw: {
        'name': i.isEven ? 'Alice' : 'You',
        'is_user': i.isOdd,
        'send_date': '2026-12-25 10:00:$i$swipeSuffix',
        'mes': texts[i],
        'swipe_id': 0,
        'swipes': [texts[i]],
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
    ),
];

RemoteJob _job(String id, String state, {int updated = 1}) => RemoteJob(
  id: id,
  action: RemoteActions.send,
  state: state,
  created: 1,
  updated: updated,
);

PendingRequest _unknownPending() {
  final now = DateTime.now().millisecondsSinceEpoch;
  return PendingRequest(
    requestId: generateRequestId(),
    target: _target,
    action: RemoteActions.send,
    epoch: 'ep-1',
    state: PendingRequestState.unknown,
    error: 'QUEUE_EXPIRED',
    text: 'synthetic',
    account: 'alice',
    serverVersion: '0.1.22',
    createdAt: now,
    updatedAt: now,
  );
}

class _DelayedPendingRepo extends StRepository {
  _DelayedPendingRepo({
    required super.client,
    required super.db,
    required super.account,
  });

  Completer<List<PendingRequest>>? gate;
  bool listCalled = false;

  @override
  Future<List<PendingRequest>> listPendingForTarget(
    String avatar,
    String chat,
  ) {
    listCalled = true;
    final current = gate;
    if (current != null) return current.future;
    return super.listPendingForTarget(avatar, chat);
  }
}

// 轮询等待的是异步完成条件，而不是延迟上限；保持宽松默认预算，
// 避免 Windows CI 的调度/IO 抖动让完全正确的实现误报超时。
Future<void> _waitFor(
  bool Function() condition, {
  String reason = 'condition',
  Duration timeout = const Duration(seconds: 4),
}) async {
  final sw = Stopwatch()..start();
  while (!condition()) {
    if (sw.elapsed > timeout) fail('等待超时：$reason');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late AppDb db;
  late _FakeClient client;
  late StRepository repo;
  late SyncCoordinator coordinator;
  late List<SyncEvent> events;
  late StreamSubscription<SyncEvent> sub;
  late Directory tempDir;

  Future<void> open({
    NetworkStatusSource? network,
    Duration? idleInterval,
    StRepository Function(AppDb db, _FakeClient client)? repoFactory,
  }) async {
    tempDir = await Directory.systemTemp.createTemp('stgo-sync-test-');
    db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    client = _FakeClient();
    repo = repoFactory == null
        ? StRepository(client: client, db: db, account: 'alice')
        : repoFactory(db, client);
    coordinator = SyncCoordinator(
      repo: repo,
      network: network,
      idleInterval: idleInterval ?? const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    events = [];
    sub = coordinator.events.listen(events.add);
  }

  Future<void> close() async {
    await sub.cancel();
    coordinator.dispose();
    client.close();
    await db.close();
    await tempDir.delete(recursive: true);
  }

  bool hasSnapshot(String version, {String? contains}) => events.any(
    (e) =>
        e is SyncSnapshotEvent &&
        e.chatVersion == version &&
        (contains == null || e.messages.any((m) => m.mes.contains(contains))),
  );

  SyncSnapshotEvent lastSnapshot() =>
      events.whereType<SyncSnapshotEvent>().last;

  SyncPendingEvent? lastPending() {
    final rows = events.whereType<SyncPendingEvent>().toList();
    return rows.isEmpty ? null : rows.last;
  }

  test('文字回复与迟到图自动同步，快照变化不结束任务轮询', () async {
    late String version;
    late String? jobId;
    late String jobState;
    late int jobUpdated;
    late List<ChatMessage> current;
    final keep = _KeepAlive();
    await open();
    coordinator.dispose();
    coordinator = SyncCoordinator(
      repo: repo,
      keepAlive: keep.hooks,
      idleInterval: const Duration(milliseconds: 25),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    await sub.cancel();
    events = [];
    sub = coordinator.events.listen(events.add);

    version = 'v0';
    jobId = null;
    jobState = RemoteJobStates.queued;
    jobUpdated = 1;
    current = _msgs(const ['你好，我是 Alice']);

    client.onObserve = (t) async => _obs(
      chatVersion: version,
      jobs: [if (jobId != null) _job(jobId, jobState, updated: jobUpdated)],
    );
    client.onChat = (a, c) async {
      // 用快照版本尾部模拟图片在后续版本补齐。
      final imgReady = version == 'v4';
      final pendingImg = version == 'v3' || version == 'v4';
      return _msgs(
        current.map((m) => m.mes).toList(),
        imageOn: pendingImg ? 2 : -1,
        imageReady: imgReady,
      );
    };

    coordinator.attachReader(_target);
    await _waitFor(() => hasSnapshot('v0'), reason: '首屏快照');

    version = 'v1';
    current = _msgs(const ['你好，我是 Alice', '你好']);
    final pending = await repo.enqueuePending(
      target: _target,
      action: RemoteActions.send,
      epoch: 'ep-1',
      text: '你好',
      serverVersion: '0.1.22',
    );
    jobId = pending.requestId;
    jobState = RemoteJobStates.queued;
    coordinator.trackPending(pending);
    await _waitFor(() => hasSnapshot('v1', contains: '你好'), reason: '用户楼快照');
    expect(lastPending()!.pending!.state, PendingRequestState.sent);
    expect(keep.texts, contains('ST-Go：alice.png'));

    // 电脑端接单并生成文字；版本继续变化。
    version = 'v2';
    jobState = RemoteJobStates.claimed;
    jobUpdated = 2;
    await _waitFor(
      () => lastPending()!.pending!.job!.state == RemoteJobStates.claimed,
      reason: 'claimed',
    );

    version = 'v3';
    jobState = RemoteJobStates.replied;
    jobUpdated = 3;
    current = _msgs(const ['你好，我是 Alice', '你好', '最终回复']);
    await _waitFor(() => hasSnapshot('v3', contains: '最终回复'), reason: '文字回复快照');
    expect(lastPending()!.pending!.job!.state, RemoteJobStates.replied);

    // 任务仍是 replied 时又读了一次快照（内容不变），轮询不能因此停止。
    final callsBefore = client.observeCalls;
    await _waitFor(
      () => client.observeCalls >= callsBefore + 2,
      reason: '快照变化后任务仍继续轮询',
    );
    expect(lastPending()!.pending!.job!.state, RemoteJobStates.replied);

    // 迟到图片：任务先终态，随后（或同时）以同版本号的新内容到达。
    version = 'v4';
    jobState = RemoteJobStates.done;
    jobUpdated = 4;
    await _waitFor(
      () => lastPending()!.pending!.job!.state == RemoteJobStates.done,
      reason: 'done',
    );
    await _waitFor(
      () => hasSnapshot('v4', contains: '最终回复'),
      reason: '迟到图版本快照',
    );
    final snap = lastSnapshot();
    expect(
      snap.updatedIndexes,
      contains(2),
      reason: '正文未变但 raw 中迟到图片完成，应判定第 3 楼更新',
    );
    final rawExtra = snap.messages[2].raw['extra'] as Map;
    final images = rawExtra['bbiImage'] as List;
    expect((images.first as Map)['status'], 'ready');

    final cached = await repo.cachedChat(_target.avatar, _target.chat);
    expect(cached, isNotNull);
    final cachedImages =
        ((cached!.messages[2].raw['extra'] as Map)['bbiImage'] as List);
    expect((cachedImages.first as Map)['status'], 'ready');
    expect((cachedImages.first as Map)['path'], '/user/images/2026/late.png');

    // 到终态后不再核对、不再入队重复请求、释放保活。
    await _waitFor(() => !coordinator.hasPendingWork, reason: '终态');
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(keep.release, 1);
    expect(client.enqueueCalls, 1);
    expect(coordinator.pendingFor(_target)?.requestId, pending.requestId);
  });

  test('同一目标的待核对任务在角色名加载后刷新保活文案', () async {
    final keep = _KeepAlive()..labelText = 'alice.png / chat1';
    await open();
    coordinator.dispose();
    coordinator = SyncCoordinator(
      repo: repo,
      keepAlive: keep.hooks,
      idleInterval: const Duration(milliseconds: 25),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    await sub.cancel();
    events = [];
    sub = coordinator.events.listen(events.add);
    final job = _job('req-keep-1', RemoteJobStates.queued);
    client.onObserve = (t) async => _obs(chatVersion: 'v0', jobs: [job]);
    final pending = PendingRequest(
      requestId: job.id,
      target: _target,
      action: RemoteActions.send,
      epoch: 'ep-1',
      state: PendingRequestState.sent,
      text: '你好',
      job: job,
      account: 'alice',
      serverVersion: '0.1.22',
      createdAt: 1,
      updatedAt: 1,
    );
    coordinator.trackPending(pending);
    await _waitFor(
      () => keep.texts.contains('alice.png / chat1'),
      reason: '角色资料未加载时的回退文案',
    );
    keep.labelText = '爱丽丝 / chat1';
    await _waitFor(
      () => keep.texts.contains('爱丽丝 / chat1'),
      reason: '同一目标角色名加载后应刷新通知',
    );
  });

  test('旧插件拒绝精确核对：转人工核对停止轮询与保活，但本地仍阻塞新发送', () async {
    final keep = _KeepAlive();
    await open();
    coordinator.dispose();
    coordinator = SyncCoordinator(
      repo: repo,
      keepAlive: keep.hooks,
      idleInterval: const Duration(milliseconds: 25),
      queuePollInterval: const Duration(milliseconds: 10),
      repliedPollInterval: const Duration(milliseconds: 10),
    );
    await sub.cancel();
    events = [];
    sub = coordinator.events.listen(events.add);
    client.onObserve = (t) async => _obs(chatVersion: 'v1');
    client.onRecovery =
        ({required target, required epoch, required requestId}) async =>
            throw const StException(
              StChannel.protocol,
              'REQUEST_CONFLICT',
              statusCode: 409,
            );
    final pending = PendingRequest(
      requestId: 'req-old-plugin',
      target: _target,
      action: RemoteActions.send,
      epoch: 'ep-1',
      state: PendingRequestState.unconfirmed,
      text: '旧插件无法核对',
      account: 'alice',
      serverVersion: '0.1.22',
      createdAt: 1,
      updatedAt: 1,
    );
    coordinator.trackPending(pending);
    await _waitFor(
      () => lastPending()?.pending?.state == PendingRequestState.unknown,
      reason: '转人工核对事件',
    );
    expect(lastPending()?.pending?.error, 'RECOVERY_UNSUPPORTED');
    await _waitFor(
      () =>
          !coordinator.hasPendingWork &&
          coordinator.scheduledTargets.isEmpty &&
          keep.release == 1,
      reason: '人工核对后停止自动轮询并释放保活',
    );
    expect(
      coordinator.pendingFor(_target),
      isNull,
      reason: '后台不再自动轮询后移除会话，但数据库 unknown 仍阻塞新发送',
    );
    final recoveryCalls = client.recoveryCalls;
    final observeCalls = client.observeCalls;
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(client.recoveryCalls, recoveryCalls);
    expect(client.observeCalls, observeCalls);
    expect(client.enqueueCalls, 0);
    await expectLater(
      repo.sendPending(
        target: _target,
        text: '不能趁人工核对时重复发送',
        epoch: 'ep-1',
        serverVersion: '0.1.22',
      ),
      throwsA(
        isA<StException>().having((e) => e.code, 'code', 'PENDING_UNRESOLVED'),
      ),
    );
    expect(client.enqueueCalls, 0);
  });

  test('人工解除占用事件清空待定状态，不发起观察或核对', () async {
    await open();
    final acknowledged = PendingRequest(
      requestId: 'req-ack',
      target: _target,
      action: RemoteActions.send,
      epoch: 'ep-1',
      state: PendingRequestState.acknowledged,
      text: '已人工核对',
      error: 'RECOVERY_UNSUPPORTED',
      account: 'alice',
      serverVersion: '0.1.22',
      createdAt: 1,
      updatedAt: 2,
    );
    coordinator.trackPending(acknowledged);
    expect(coordinator.pendingFor(_target), isNull);
    expect(lastPending()?.pending, isNull);
    expect(coordinator.hasPendingWork, isFalse);
    expect(coordinator.scheduledTargets, isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(client.observeCalls, 0);
    expect(client.recoveryCalls, 0);
  });

  test('快照增量 diff：新增、修改、删除及无变化可区分', () async {
    var version = 'v1';
    var current = _msgs(const ['A', 'B']);
    await open();
    client.onObserve = (t) async => _obs(chatVersion: version);
    client.onChat = (a, c) async => current;

    coordinator.attachReader(_target);
    await _waitFor(() => hasSnapshot('v1'));
    expect(lastSnapshot().addedIndexes, [0, 1]);
    expect(lastSnapshot().updatedIndexes, isEmpty);
    expect(lastSnapshot().removedIndexes, isEmpty);

    version = 'v2';
    current = _msgs(const ['A2', 'B', 'C']);
    await _waitFor(() => hasSnapshot('v2'));
    expect(lastSnapshot().updatedIndexes, [0]);
    expect(lastSnapshot().addedIndexes, [2]);
    expect(lastSnapshot().removedIndexes, isEmpty);

    version = 'v3';
    current = _msgs(const ['A2']);
    await _waitFor(() => hasSnapshot('v3'));
    expect(lastSnapshot().updatedIndexes, isEmpty);
    expect(lastSnapshot().addedIndexes, isEmpty);
    expect(lastSnapshot().removedIndexes, [1, 2]);
    expect(lastSnapshot().changed, isTrue);

    // 同版本重新拉取且内容相同：不算变化，但仍推送快照结果。
    final before = events.whereType<SyncSnapshotEvent>().length;
    final refreshed = await coordinator.refreshNow(
      _target,
      forceSnapshot: true,
    );
    expect(refreshed, isNotNull);
    await _waitFor(
      () => events.whereType<SyncSnapshotEvent>().length > before,
      reason: '强制重读快照',
    );
    expect(lastSnapshot().changed, isFalse);
    await close();
  });

  test('旧版本快照迟到时丢弃，不覆盖新版本、不进 UI 事件和缓存', () async {
    var version = 'v1';
    var current = _msgs(const ['A']);
    var hold = false;
    Completer<List<ChatMessage>>? held;
    await open();
    client.onObserve = (t) async => _obs(chatVersion: version);
    client.onChat = (a, c) async {
      if (hold) {
        hold = false;
        held = Completer<List<ChatMessage>>();
        return held!.future;
      }
      return current;
    };

    coordinator.attachReader(_target);
    await _waitFor(() => hasSnapshot('v1'));

    version = 'v2';
    hold = true;
    await _waitFor(() => held != null, reason: 'v2 快照请求发出');

    version = 'v3';
    current = _msgs(const ['A3 最新']);
    // 不能用累计 observeCalls：在等待 held 的间隙里，空闲轮询可能已经发出
    // 一次仍读到 v2 的 observe，导致这里提前放开旧快照而误报。
    // 显式等待一次读到 v3 的 observe 完成，保证 coordinator 已推进 seenVersion。
    RemoteObserve? refreshed;
    for (var i = 0; i < 10 && refreshed?.chatVersion != 'v3'; i++) {
      refreshed = await coordinator.refreshNow(_target);
    }
    expect(refreshed?.chatVersion, 'v3', reason: 'v3 observe 完成后再放行旧快照');
    expect(hasSnapshot('v2'), isFalse);

    held!.complete(_msgs(const ['A2 过期']));
    await _waitFor(() => hasSnapshot('v3'), reason: '重取最新快照');
    expect(hasSnapshot('v2'), isFalse);
    expect(
      events.whereType<SyncSnapshotEvent>().any(
        (e) => e.messages.any((m) => m.mes.contains('过期')),
      ),
      isFalse,
    );
    expect(lastSnapshot().messages.single.mes, 'A3 最新');
    final cached = await repo.cachedChat(_target.avatar, _target.chat);
    expect(cached!.messages.single.mes, 'A3 最新');
    await close();
  });

  test('落盘窗口版本前进时撤销旧快照写入，失败重取不污染缓存', () async {
    var version = 'v1';
    var current = _msgs(const ['A1 基线']);
    var failChat = false;
    await open();
    client.onObserve = (t) async => _obs(chatVersion: version);
    client.onChat = (a, c) async {
      if (failChat) {
        throw StException(
          StChannel.protocol,
          'BAD_RESPONSE',
          detail: '模拟 v3 快照重取失败',
        );
      }
      return current;
    };

    coordinator.attachReader(_target);
    await _waitFor(() => hasSnapshot('v1'));
    expect(
      (await repo.cachedChat(
        _target.avatar,
        _target.chat,
      ))!.messages.single.mes,
      'A1 基线',
    );

    var hookCalls = 0;
    db.debugBeforeSnapshotCommit = () async {
      hookCalls++;
      if (hookCalls > 1) return;
      // 在 v2 已通过前置版本检查、尚未写库的窗口内，observe 已推进到 v3。
      version = 'v3';
      current = _msgs(const ['A3 最新']);
      failChat = true;
      final refreshed = await coordinator.refreshNow(_target);
      expect(refreshed?.chatVersion, 'v3');
    };
    version = 'v2';
    current = _msgs(const ['A2 中间版本']);
    final refreshed = await coordinator.refreshNow(_target);
    expect(refreshed?.chatVersion, 'v2');
    await _waitFor(() => hookCalls >= 1, reason: 'v2 快照进入落盘窗口');
    await _waitFor(
      () => events.whereType<SyncSnapshotErrorEvent>().isNotEmpty,
      reason: 'v3 重取失败已上报',
    );
    db.debugBeforeSnapshotCommit = null;

    expect(hasSnapshot('v2'), isFalse, reason: '旧版本不得推给界面');
    final cached = await repo.cachedChat(_target.avatar, _target.chat);
    expect(
      cached!.messages.single.mes,
      'A1 基线',
      reason: '已观察到 v3 时，v2 的迟到落盘必须回滚，不能污染缓存',
    );

    // 重取成功后才能更新缓存与界面。
    failChat = false;
    version = 'v4';
    current = _msgs(const ['A4 恢复']);
    final recovered = await coordinator.refreshNow(_target);
    expect(recovered?.chatVersion, 'v4');
    await _waitFor(() => hasSnapshot('v4'), reason: '恢复后的最新快照');
    final healed = await repo.cachedChat(_target.avatar, _target.chat);
    expect(healed!.messages.single.mes, 'A4 恢复');
    await close();
  });

  test('前后台切换：后台无任务不轮询，回前台立即刷新；离页与切目标取消旧请求', () async {
    var version = 'v1';
    var current = _msgs(const ['第一版']);
    await open();
    client.onObserve = (t) async => _obs(chatVersion: version);
    client.onChat = (a, c) async => current;

    coordinator.attachReader(_target);
    await _waitFor(() => hasSnapshot('v1'));

    coordinator.setAppActive(false);
    // 等在飞的 observe 收尾，再确认后台空闲完全不轮询。
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final idleCalls = client.observeCalls;
    final idleChats = client.chatCalls;
    await Future<void>.delayed(const Duration(milliseconds: 160));
    expect(client.observeCalls, idleCalls, reason: '后台无待核对任务必须停轮询');
    expect(client.chatCalls, idleChats);
    expect(coordinator.scheduledTargets, isEmpty);

    version = 'v2';
    current = _msgs(const ['电脑主动更新']);
    coordinator.setAppActive(true);
    await _waitFor(() => hasSnapshot('v2'), reason: '回前台立即刷新');
    expect(lastSnapshot().messages.single.mes, '电脑主动更新');

    // 重复 attach 不产生重复定时器/并发 observe。
    coordinator.attachReader(_target);
    coordinator.attachReader(_target);
    // 快照事件可能先于本轮 observe 收尾与下一次定时器挂接发出；
    // 固定 90ms 在慢机器上会误报无定时器，改为等待目标真正进入调度。
    await _waitFor(
      () => coordinator.scheduledTargets.contains(_target),
      reason: '重复挂接后只保留一个目标定时器',
    );
    expect(coordinator.scheduledTargets, {_target});
    expect(client.maxActiveObserves, 1);

    coordinator.detachReader(_target);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final detachedCalls = client.observeCalls;
    version = 'v3';
    current = _msgs(const ['离页后的更新']);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(client.observeCalls, detachedCalls, reason: '离页后不得继续同步');
    expect(hasSnapshot('v3'), isFalse);
    expect(coordinator.scheduledTargets, isEmpty);

    // 切到另一条聊天：旧目标不再被请求，只有新目标被同步。
    coordinator.attachReader(_target);
    await _waitFor(() => hasSnapshot('v3'));
    var otherVersion = 'o1';
    client.onObserve = (t) async =>
        _obs(chatVersion: t == _other ? otherVersion : version);
    coordinator.attachReader(_other);
    await _waitFor(
      () => events.anyType<SyncSnapshotEvent>((e) => e.target == _other),
      reason: '新目标同步',
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final afterSwitch = client.observeCalls;
    version = 'v4-old-target';
    otherVersion = 'o2';
    await _waitFor(
      () => events.anyType<SyncSnapshotEvent>(
        (e) => e.target == _other && e.chatVersion == 'o2',
      ),
      reason: '新目标继续同步',
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(client.observeCalls > afterSwitch, isTrue);
    expect(hasSnapshot('v4-old-target'), isFalse);

    coordinator.dispose();
    await _waitFor(() => coordinator.scheduledTargets.isEmpty);
    await close();
  });

  test('进程重启后从未确认请求恢复核对：原 requestId 查到终态，不重发', () async {
    var version = 'v1';
    var current = _msgs(const ['旧消息']);
    await open();
    client.onObserve = (t) async => _obs(chatVersion: version);
    client.onChat = (a, c) async => current;
    client.onEnqueue =
        ({
          required target,
          required epoch,
          required requestId,
          required action,
          text,
          ref,
          destination,
        }) async {
          throw const StException(StChannel.network, 'TIMEOUT');
        };

    final unconfirmed = await repo.enqueuePending(
      target: _target,
      action: RemoteActions.send,
      epoch: 'ep-1',
      text: '发送后断线',
      serverVersion: '0.1.22',
    );
    expect(unconfirmed.state, PendingRequestState.unconfirmed);
    expect(client.enqueueCalls, 1);

    // 模拟 App 被杀后重新启动：新 AppDb 实例读取同一个数据库文件。
    final dir = await Directory.systemTemp.createTemp('stgo-sync-');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/state.db';
    final fileDb = await AppDb.open(path: path);
    final fileClient = _FakeClient();
    fileClient.onEnqueue =
        ({
          required target,
          required epoch,
          required requestId,
          required action,
          text,
          ref,
          destination,
        }) async {
          throw const StException(StChannel.network, 'TIMEOUT');
        };
    final fileRepo = StRepository(
      client: fileClient,
      db: fileDb,
      account: 'alice',
    );
    final saved = await fileRepo.enqueuePending(
      target: _target,
      action: RemoteActions.send,
      epoch: 'ep-1',
      text: '重启前未确认',
      serverVersion: '0.1.22',
    );
    expect(saved.state, PendingRequestState.unconfirmed);
    await fileDb.close();

    // 重新打开（同一文件）并用新协调器从库中恢复。
    final reopenedDb = await AppDb.open(path: path);
    final reopenedClient = _FakeClient();
    final reopenedRepo = StRepository(
      client: reopenedClient,
      db: reopenedDb,
      account: 'alice',
    );
    var reopenedObserved = false;
    reopenedClient.onObserve = (t) async {
      reopenedObserved = true;
      return _obs(
        chatVersion: 'v2',
        jobs: [_job(saved.requestId, RemoteJobStates.done, updated: 2)],
      );
    };
    reopenedClient.onChat = (a, c) async =>
        _msgs(const ['旧消息', '重启前未确认', '最终回复']);
    final reopened = SyncCoordinator(
      repo: reopenedRepo,
      idleInterval: const Duration(milliseconds: 25),
      queuePollInterval: const Duration(milliseconds: 15),
    );
    final reopenedEvents = <SyncEvent>[];
    final reopenedSub = reopened.events.listen(reopenedEvents.add);
    reopened.attachReader(_target);
    await _waitFor(
      () => reopenedEvents.any(
        (e) =>
            e is SyncPendingEvent &&
            e.pending?.requestId == saved.requestId &&
            e.pending?.job?.state == RemoteJobStates.done,
      ),
      reason: '恢复核对到终态',
    );
    await _waitFor(
      () => reopenedEvents.any(
        (e) => e is SyncSnapshotEvent && e.chatVersion == 'v2',
      ),
      reason: '恢复后同步最新快照',
    );
    expect(reopenedObserved, isTrue);
    expect(reopenedClient.enqueueCalls, 0, reason: '不得自动重发新请求');
    final restored = reopened.pendingFor(_target);
    expect(restored, isNotNull);
    expect(StRepository.blocksNewRequest(restored!), isFalse);
    expect(restored.requestId, saved.requestId);
    expect(restored.state, PendingRequestState.sent);
    await reopenedSub.cancel();
    reopened.dispose();
    reopenedClient.close();
    await reopenedDb.close();
    await close();
  });

  test('后台有待核对任务继续轮询直至终态，结束后停止空闲轮询', () async {
    var version = 'v1';
    String? jobId;
    var jobState = RemoteJobStates.queued;
    var jobUpdated = 1;
    var current = _msgs(const ['开始']);
    await open();
    client.onObserve = (t) async => _obs(
      chatVersion: version,
      jobs: [if (jobId != null) _job(jobId, jobState, updated: jobUpdated)],
    );
    client.onChat = (a, c) async => current;

    coordinator.attachReader(_target);
    await _waitFor(() => hasSnapshot('v1'), reason: '首屏快照');

    final pending = await repo.enqueuePending(
      target: _target,
      action: RemoteActions.send,
      epoch: 'ep-1',
      text: '后台任务',
      serverVersion: '0.1.22',
    );
    jobId = pending.requestId;
    jobState = RemoteJobStates.queued;
    version = 'v2';
    current = _msgs(const ['开始', '后台任务']);
    coordinator.trackPending(pending);
    await _waitFor(() => hasSnapshot('v2'), reason: '用户楼快照');

    coordinator.setAppActive(false);
    await _waitFor(() => client.observeCalls >= 4, reason: '后台仍有待核对任务时继续轮询');
    jobState = RemoteJobStates.claimed;
    jobUpdated = 2;
    await _waitFor(
      () => lastPending()!.pending!.job!.state == RemoteJobStates.claimed,
      reason: '后台收到 claimed',
    );
    jobState = RemoteJobStates.replied;
    jobUpdated = 3;
    version = 'v3';
    current = _msgs(const ['开始', '后台任务', '后台最终回复']);
    await _waitFor(
      () => lastPending()!.pending!.job!.state == RemoteJobStates.replied,
      reason: '后台收到 replied',
    );
    jobState = RemoteJobStates.done;
    jobUpdated = 4;
    await _waitFor(
      () => lastPending()!.pending!.job!.state == RemoteJobStates.done,
      reason: '后台收到 done',
    );
    await _waitFor(() => hasSnapshot('v3'), reason: '后台任务终态后刷新快照');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final settledCalls = client.observeCalls;
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(client.observeCalls, settledCalls, reason: '任务终态后后台停止轮询');
    expect(coordinator.scheduledTargets, isEmpty);
    expect(coordinator.hasPendingWork, isFalse);
    await close();
  });

  test('回前台时后台 observe 仍在飞：完成后立即补一轮，不等空闲定时器', () async {
    var version = 'v1';
    var current = _msgs(const ['旧内容']);
    await open();
    final slow = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(seconds: 5),
      backgroundInterval: const Duration(seconds: 5),
      queuePollInterval: const Duration(seconds: 5),
      repliedPollInterval: const Duration(seconds: 5),
    );
    final slowEvents = <SyncEvent>[];
    final slowSub = slow.events.listen(slowEvents.add);
    final started = Completer<void>();
    final gate = Completer<RemoteObserve>();
    var held = false;
    client.onObserve = (t) async {
      if (!held) {
        held = true;
        started.complete();
        return gate.future;
      }
      return _obs(chatVersion: version);
    };
    client.onChat = (a, c) async => current;

    slow.attachReader(_target);
    await started.future;

    // observe 在飞时切后台再立刻回前台，随后旧请求才返回。
    slow.setAppActive(false);
    slow.setAppActive(true);
    version = 'v2';
    current = _msgs(const ['旧内容', '回前台后的新内容']);
    gate.complete(_obs(chatVersion: 'v1'));

    await _waitFor(
      () => slowEvents.any(
        (e) => e is SyncSnapshotEvent && e.chatVersion == 'v2',
      ),
      reason: '回前台后应立刻补一轮 observe 并拿到 v2 快照',
    );
    expect(
      slowEvents.whereType<SyncSnapshotEvent>().last.messages.last.mes,
      '回前台后的新内容',
    );
    await slowSub.cancel();
    slow.dispose();
    await close();
  });

  test('observe 失败保留错误并自动重试，恢复后清理错误且不丢缓存', () async {
    var failures = 2;
    await open();
    client.onObserve = (t) async {
      if (failures > 0) {
        failures--;
        throw const StException(StChannel.protocol, 'BAD_RESPONSE');
      }
      return _obs(chatVersion: 'v1');
    };
    client.onChat = (a, c) async => _msgs(const ['恢复后的聊天']);

    coordinator.attachReader(_target);
    await _waitFor(
      () => events.whereType<SyncObserveEvent>().any((e) => e.error != null),
      reason: '记录 observe 错误',
    );
    expect(events.whereType<SyncSnapshotEvent>(), isEmpty);
    expect(coordinator.latestError(_target), isNotNull);

    await _waitFor(() => hasSnapshot('v1'), reason: '自动重试成功');
    expect(coordinator.latestError(_target), isNull);
    final lastObserve = events.whereType<SyncObserveEvent>().last;
    expect(lastObserve.error, isNull);
    expect(lastObserve.observe?.chatVersion, 'v1');
    await close();
  });

  test('启动探测迟到的旧在线结果不覆盖随后到达的离线事件', () async {
    final staleProbe = Completer<bool>();
    final network = _FakeNetwork()..onCurrent = () => staleProbe.future;
    await open(network: network);
    await _waitFor(() => network.currentCalls == 1, reason: '启动时发出网络探测');
    final onlineEvents = <bool>[];
    final onlineSub = coordinator.onlineChanges.listen(onlineEvents.add);

    network.set(false);
    await _waitFor(
      () => !coordinator.isOnline && onlineEvents.contains(false),
      reason: '随后到达的离线事件先生效',
    );
    coordinator.attachReader(_target);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(client.observeCalls, 0, reason: '离线期间不应发起 observe');
    staleProbe.complete(true);
    await Future<void>.delayed(const Duration(milliseconds: 60));

    expect(coordinator.isOnline, isFalse, reason: '启动时迟到的旧在线探测不能覆盖更新的离线事件');
    expect(client.observeCalls, 0, reason: '迟到旧探测不能把离线会话误恢复为在线并发起自动同步');
    expect(onlineEvents, [false], reason: '过期探测不得发出假的恢复在线事件');
    await onlineSub.cancel();
    await network.close();
    await close();
  });

  test('启动探测迟到的旧离线结果不覆盖随后到达的在线事件', () async {
    final staleProbe = Completer<bool>();
    final network = _FakeNetwork()..onCurrent = () => staleProbe.future;
    await open(network: network);
    await _waitFor(() => network.currentCalls == 1, reason: '启动时发出网络探测');
    final onlineEvents = <bool>[];
    final onlineSub = coordinator.onlineChanges.listen(onlineEvents.add);

    network.set(true);
    await Future<void>.delayed(Duration.zero);
    staleProbe.complete(false);
    await Future<void>.delayed(const Duration(milliseconds: 60));

    expect(coordinator.isOnline, isTrue, reason: '启动时迟到的旧离线探测不能把更新的在线事件覆盖成离线');
    expect(onlineEvents, isEmpty, reason: '过期探测不得发出假的离线事件');
    await onlineSub.cancel();
    await network.close();
    await close();
  });

  test('离线暂停空闲轮询并显示离线错误，恢复联网立即完整对账（版本未变也刷新快照）', () async {
    final network = _FakeNetwork();
    await open(network: network);
    var texts = const ['离线前正文'];
    client.onObserve = (t) async => _obs(chatVersion: 'v1');
    client.onChat = (a, c) async => _msgs(texts);

    coordinator.attachReader(_target);
    await _waitFor(() => hasSnapshot('v1'), reason: '首屏快照');
    final onlineEvents = <bool>[];
    final onlineSub = coordinator.onlineChanges.listen(onlineEvents.add);

    network.set(false);
    await _waitFor(() => !coordinator.isOnline, reason: '进入离线状态');
    expect(coordinator.latestError(_target)?.code, 'OFFLINE');
    final offlineObserves = client.observeCalls;
    // 远大于 idleInterval 的等待内不应再发起任何空闲 observe。
    await Future<void>.delayed(const Duration(milliseconds: 140));
    expect(client.observeCalls, offlineObserves, reason: '离线时定时轮询暂停');

    // 即使 chatVersion 没变，恢复网络也要强制重新拉取快照完成完整对账。
    texts = const ['离线前正文', '离线期间服务端写入的新楼'];
    network.set(true);
    await _waitFor(
      () => events.any(
        (e) =>
            e is SyncSnapshotEvent &&
            e.messages.length == 2 &&
            e.messages.last.mes == '离线期间服务端写入的新楼',
      ),
      reason: '恢复联网后强制快照对账',
    );
    expect(coordinator.isOnline, isTrue);
    expect(coordinator.latestError(_target), isNull);
    expect(onlineEvents, [false, true]);
    expect(client.observeCalls, greaterThan(offlineObserves));
    await onlineSub.cancel();
    await network.close();
    await close();
  });

  test('离线后迟到的 observe 成功回执不清除离线错误，联网后重新对账', () async {
    final network = _FakeNetwork();
    await open(network: network);
    final gate = Completer<RemoteObserve>();
    client.onObserve = (t) {
      if (!gate.isCompleted && client.observeCalls == 1) return gate.future;
      return Future.value(_obs(chatVersion: 'v1'));
    };
    client.onChat = (a, c) async => _msgs(const ['联网恢复后的聊天']);

    coordinator.attachReader(_target);
    await _waitFor(() => client.observeCalls == 1, reason: '首次 observe 在飞');
    network.set(false);
    await _waitFor(() => !coordinator.isOnline, reason: '进入离线状态');
    expect(coordinator.latestError(_target)?.code, 'OFFLINE');

    // 旧代码会在在飞请求成功后无条件 s.error = null，清掉 OFFLINE 且不重建快照。
    gate.complete(_obs(chatVersion: 'v1'));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(coordinator.isOnline, isFalse);
    expect(
      coordinator.latestError(_target)?.code,
      'OFFLINE',
      reason: '离线期间迟到的成功回执不得清除离线错误',
    );
    expect(hasSnapshot('v1'), isFalse, reason: '离线期间不应用新增/迟到快照');

    network.set(true);
    await _waitFor(
      () => hasSnapshot('v1', contains: '联网恢复后的聊天'),
      reason: '恢复联网后重新 observe 并拉取快照',
    );
    expect(coordinator.latestError(_target), isNull);
    expect(client.observeCalls, greaterThanOrEqualTo(2));
    await network.close();
    await close();
  });

  test('离线期间不重置待定请求，恢复后立即用原 requestId 对账且不产生新请求', () async {
    final network = _FakeNetwork();
    await open(network: network);
    late String jobId;
    var jobState = RemoteJobStates.queued;
    var jobUpdated = 1;
    client.onObserve = (t) async => _obs(
      chatVersion: 'v1',
      jobs: [_job(jobId, jobState, updated: jobUpdated)],
    );
    client.onChat = (a, c) async => _msgs(const ['聊天']);

    final pending = await repo.enqueuePending(
      target: _target,
      action: RemoteActions.send,
      epoch: 'ep-1',
      text: '离线时排队',
      serverVersion: '0.1.22',
    );
    final enqueueBeforeReconnect = client.enqueueCalls;
    jobId = pending.requestId;
    coordinator.trackPending(pending, initialObserve: _obs(chatVersion: 'v1'));
    coordinator.attachReader(_target);
    await _waitFor(
      () => lastPending()?.pending?.job?.state == RemoteJobStates.queued,
      reason: '初始 queued',
    );

    network.set(false);
    await _waitFor(() => !coordinator.isOnline, reason: '离线');
    final offlineObserves = client.observeCalls;
    jobState = RemoteJobStates.claimed;
    jobUpdated = 2;
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(client.observeCalls, offlineObserves);
    expect(
      coordinator.pendingFor(_target)?.job?.state,
      RemoteJobStates.queued,
      reason: '离线时无法核对，不能猜已接单',
    );

    network.set(true);
    await _waitFor(
      () =>
          lastPending()?.pending?.job?.state == RemoteJobStates.claimed &&
          coordinator.pendingFor(_target)?.job?.state ==
              RemoteJobStates.claimed,
      reason: '恢复后原请求核对到 claimed',
    );
    expect(lastPending()!.pending!.requestId, jobId);
    expect(
      client.enqueueCalls,
      enqueueBeforeReconnect,
      reason: '恢复不能自动重发或新建请求',
    );
    final rows = await repo.listPendingForTarget(_target.avatar, _target.chat);
    expect(rows.map((p) => p.requestId).toSet(), {jobId});
    await network.close();
    await close();
  });

  test('启动时已离线则不发起请求；联网后自动开始首次对账', () async {
    final network = _FakeNetwork(online: false);
    await open(network: network);
    client.onObserve = (t) async => _obs(chatVersion: 'v1');
    client.onChat = (a, c) async => _msgs(const ['联网后出现']);
    await _waitFor(() => !coordinator.isOnline, reason: '初始离线探测');

    coordinator.attachReader(_target);
    await _waitFor(
      () => coordinator.latestError(_target)?.code == 'OFFLINE',
      reason: '离线提示',
    );
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(client.observeCalls, 0);
    expect(events.whereType<SyncSnapshotEvent>(), isEmpty);

    network.set(true);
    await _waitFor(
      () => hasSnapshot('v1', contains: '联网后出现'),
      reason: '联网后自动首次对账',
    );
    expect(coordinator.latestError(_target), isNull);
    await network.close();
    await close();
  });

  test('手动强制刷新在版本变化时只拉取并推送一次快照', () async {
    var version = 'v1';
    var current = _msgs(const ['A']);
    await open(idleInterval: const Duration(seconds: 10));
    client.onObserve = (t) async => _obs(chatVersion: version);
    client.onChat = (a, c) async => current;
    coordinator.attachReader(_target);
    await _waitFor(() => hasSnapshot('v1'), reason: '首屏快照');

    version = 'v2';
    current = _msgs(const ['A2']);
    final chatsBefore = client.chatCalls;
    final snapshotsBefore = events.whereType<SyncSnapshotEvent>().length;
    final observed = await coordinator.refreshNow(_target, forceSnapshot: true);
    expect(observed?.chatVersion, 'v2');
    await _waitFor(() => hasSnapshot('v2', contains: 'A2'), reason: '手动刷新快照');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(client.chatCalls - chatsBefore, 1, reason: '一次手动强制刷新在版本变化后只能拉取一份快照');
    expect(
      events.whereType<SyncSnapshotEvent>().length - snapshotsBefore,
      1,
      reason: '一次手动强制刷新不能推送重复的快照事件',
    );
    expect(lastSnapshot().chatVersion, 'v2');
    await close();
  });

  test('observe 在飞期间再次 refreshNow，等待者只在各自请求的新回执后完成', () async {
    await open(idleInterval: const Duration(hours: 1));
    var version = 'v1';
    client.onObserve = (t) async => _obs(chatVersion: version);
    client.onChat = (a, c) async => _msgs(const ['A']);
    coordinator.attachReader(_target);
    await _waitFor(() => hasSnapshot('v1'), reason: '首屏快照');
    final baselineCalls = client.observeCalls;

    var observeIndex = 0;
    final firstCall = Completer<RemoteObserve>();
    final secondCall = Completer<RemoteObserve>();
    client.onObserve = (t) {
      observeIndex++;
      if (observeIndex == 1) return firstCall.future;
      if (observeIndex == 2) return secondCall.future;
      return Future.value(_obs(chatVersion: 'v99'));
    };

    final firstRefresh = coordinator.refreshNow(_target);
    await _waitFor(
      () => client.observeCalls == baselineCalls + 1,
      reason: '第一轮 observe 发出',
    );
    final secondRefresh = coordinator.refreshNow(_target);
    var firstDone = false;
    var secondDone = false;
    RemoteObserve? firstResult;
    RemoteObserve? secondResult;
    unawaited(
      firstRefresh.then((value) {
        firstResult = value;
        firstDone = true;
      }),
    );
    unawaited(
      secondRefresh.then((value) {
        secondResult = value;
        secondDone = true;
      }),
    );

    firstCall.complete(_obs(chatVersion: 'v2'));
    await _waitFor(() => firstDone, reason: '第一等待者完成');
    await _waitFor(
      () => client.observeCalls == baselineCalls + 2,
      reason: '第二轮 observe 发出',
    );
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(firstResult?.chatVersion, 'v2');
    expect(secondDone, isFalse, reason: '第二个 refreshNow 不能被上一轮旧回执提前完成');
    expect(coordinator.latestObserve(_target)?.chatVersion, 'v2');

    secondCall.complete(_obs(chatVersion: 'v3'));
    await secondRefresh;
    expect(
      secondResult?.chatVersion,
      'v3',
      reason: '第二个等待者需拿到自己触发的新一轮 observe 回执',
    );
    expect(secondDone, isTrue);
    expect(client.observeCalls, baselineCalls + 2);
    expect(coordinator.latestObserve(_target)?.chatVersion, 'v3');
    await close();
  });

  test('已知离线时 refreshNow 立即返回 null 且不发起网络 observe', () async {
    final network = _FakeNetwork();
    await open(network: network);
    client.onObserve = (t) async => _obs(chatVersion: 'v1');
    client.onChat = (a, c) async => _msgs(const ['离线缓存']);
    coordinator.attachReader(_target);
    await _waitFor(() => hasSnapshot('v1'), reason: '首屏快照');
    network.set(false);
    await _waitFor(() => !coordinator.isOnline, reason: '进入离线状态');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final offlineObserves = client.observeCalls;
    final sw = Stopwatch()..start();
    final result = await coordinator.refreshNow(_target, forceSnapshot: true);
    expect(result, isNull);
    expect(
      sw.elapsedMilliseconds,
      lessThan(400),
      reason: '离线手动刷新应立即结算，不等待网络超时',
    );
    expect(
      client.observeCalls,
      offlineObserves,
      reason: '已知离线时手动刷新不发起网络 observe',
    );
    expect(coordinator.latestError(_target)?.code, 'OFFLINE');
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(client.observeCalls, offlineObserves);
    await network.close();
    await close();
  });

  test('首次加载待定期间用户已解除占用，迟到的旧列表不得复活人工核对任务', () async {
    late _DelayedPendingRepo delayed;
    await open(
      repoFactory: (db, client) => delayed = _DelayedPendingRepo(
        client: client,
        db: db,
        account: 'alice',
      ),
    );
    final pending = _unknownPending();
    await db.savePending(repo.baseUrl, 'alice', pending);
    final gate = Completer<List<PendingRequest>>();
    delayed.gate = gate;
    client.onObserve = (t) async => _obs(chatVersion: 'v1');
    client.onChat = (a, c) async => _msgs(const ['缓存']);

    coordinator.attachReader(_target);
    await _waitFor(() => delayed.listCalled, reason: '首次加载待定已开始');
    final acknowledged = await repo.acknowledgePending(pending);
    expect(acknowledged.state, PendingRequestState.acknowledged);
    expect(
      StRepository.blocksNewRequest(acknowledged),
      isFalse,
      reason: '用户明确解除占用后不应再阻塞新请求',
    );
    coordinator.trackPending(acknowledged);
    final baseline = events.length;

    // DB 写入 acknowledged 之后，更早发起但迟到的列表仍包含旧 unknown 记录。
    gate.complete([pending]);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await coordinator.refreshNow(_target);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    final revived = events
        .skip(baseline)
        .whereType<SyncPendingEvent>()
        .where((e) => e.pending != null)
        .toList();
    expect(revived, isEmpty, reason: '迟到旧列表不得重新登记已 acknowledged 的待定任务');
    final pendingEvents = events.whereType<SyncPendingEvent>().toList();
    expect(pendingEvents, isNotEmpty);
    expect(pendingEvents.last.pending, isNull);
    final stored = await db.loadPending(
      repo.baseUrl,
      'alice',
      pending.requestId,
    );
    expect(stored?.state, PendingRequestState.acknowledged);
    await close();
  });
}

extension on List<SyncEvent> {
  bool anyType<E>(bool Function(E) test) => any((e) => e is E && test(e as E));
}
