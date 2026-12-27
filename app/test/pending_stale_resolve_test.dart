import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/repository.dart';

const _target = RemoteTarget(avatar: 'alice.png', chat: 'chat1');

class _RecoveryClient extends SillyTavernClient {
  _RecoveryClient() : super(baseUrl: 'http://127.0.0.1:1');

  RemoteJob? recoveryJob;
  StException? recoveryFailure;
  int recoveryCalls = 0;

  @override
  Future<RemoteJob?> remoteRecoveryStatus({
    required RemoteTarget target,
    required String epoch,
    required String requestId,
  }) async {
    recoveryCalls++;
    if (recoveryFailure != null) throw recoveryFailure!;
    return recoveryJob;
  }
}

RemoteObserve _observe({
  String epoch = 'ep-1',
  String serverVersion = '0.1.22',
  List<RemoteJob> jobs = const [],
}) => RemoteObserve(
  epoch: epoch,
  serverVersion: serverVersion,
  online: true,
  ready: true,
  jobs: jobs,
);

RemoteJob _job(
  String requestId,
  String action,
  String state, {
  required int updated,
}) => RemoteJob(
  id: requestId,
  action: action,
  state: state,
  created: 1,
  updated: updated,
);

PendingRequest _pending({
  required String requestId,
  required String action,
  required String state,
  RemoteJob? job,
  String epoch = 'ep-1',
  String serverVersion = '0.1.22',
}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return PendingRequest(
    requestId: requestId,
    target: _target,
    action: action,
    epoch: epoch,
    state: state,
    job: job,
    text: 'synthetic',
    account: 'alice',
    serverVersion: serverVersion,
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test('迟到旧 observe 不能把已终态 send 回退为旧状态或旧时间戳', () async {
    final db = await AppDb.open(path: inMemoryDatabasePath);
    final client = _RecoveryClient();
    final repo = StRepository(client: client, db: db, account: 'alice');
    final requestId = generateRequestId();
    final pending = _pending(
      requestId: requestId,
      action: RemoteActions.send,
      state: PendingRequestState.sent,
      job: _job(
        requestId,
        RemoteActions.send,
        RemoteJobStates.claimed,
        updated: 2,
      ),
    );
    await db.savePending(repo.baseUrl, 'alice', pending);

    final done = await repo.resolvePending(
      pending,
      _observe(
        jobs: [
          _job(requestId, RemoteActions.send, RemoteJobStates.done, updated: 3),
        ],
      ),
    );
    expect(done.state, PendingRequestState.sent);
    expect(done.job?.state, RemoteJobStates.done);
    expect(done.job?.updated, 3);

    // 旧 observe 同时落后于终态和 updated：无论传入旧 pending 还是新结果，
    // 都不能把本地与数据库里的终态改回 claimed 或更旧的 done(updated=2)。
    for (final lateJob in [
      _job(requestId, RemoteActions.send, RemoteJobStates.claimed, updated: 2),
      _job(requestId, RemoteActions.send, RemoteJobStates.done, updated: 2),
    ]) {
      final late = await repo.resolvePending(
        pending,
        _observe(jobs: [lateJob]),
      );
      expect(late.state, PendingRequestState.sent);
      expect(late.job?.state, RemoteJobStates.done);
      expect(late.job?.updated, 3);
      final stored = await db.loadPending(repo.baseUrl, 'alice', requestId);
      expect(stored?.job?.state, RemoteJobStates.done);
      expect(stored?.job?.updated, 3);
      expect(StRepository.blocksNewRequest(stored!), isFalse);
    }
    expect(client.recoveryCalls, 0);
    await db.close();
  });

  test('迟到精确回执不能把已终态的非 send 任务回退', () async {
    final db = await AppDb.open(path: inMemoryDatabasePath);
    final client = _RecoveryClient();
    final repo = StRepository(client: client, db: db, account: 'alice');
    final requestId = generateRequestId();
    final pending = _pending(
      requestId: requestId,
      action: RemoteActions.edit,
      state: PendingRequestState.sent,
      job: _job(
        requestId,
        RemoteActions.edit,
        RemoteJobStates.replied,
        updated: 5,
      ),
    );
    await db.savePending(repo.baseUrl, 'alice', pending);
    client.recoveryJob = _job(
      requestId,
      RemoteActions.edit,
      RemoteJobStates.done,
      updated: 7,
    );
    final done = await repo.resolvePending(pending, _observe());
    expect(done.job?.state, RemoteJobStates.done);
    expect(done.job?.updated, 7);

    client.recoveryJob = _job(
      requestId,
      RemoteActions.edit,
      RemoteJobStates.replied,
      updated: 6,
    );
    final late = await repo.resolvePending(pending, _observe());
    expect(late.job?.state, RemoteJobStates.done);
    expect(late.job?.updated, 7);
    final stored = await db.loadPending(repo.baseUrl, 'alice', requestId);
    expect(stored?.job?.state, RemoteJobStates.done);
    expect(stored?.job?.updated, 7);
    await db.close();
  });

  test('epoch 重置后的 unknown 不被迟到旧 epoch observe 复活', () async {
    final db = await AppDb.open(path: inMemoryDatabasePath);
    final client = _RecoveryClient();
    final repo = StRepository(client: client, db: db, account: 'alice');
    final requestId = generateRequestId();
    final pending = _pending(
      requestId: requestId,
      action: RemoteActions.send,
      state: PendingRequestState.queued,
    );
    await db.savePending(repo.baseUrl, 'alice', pending);

    final reset = await repo.resolvePending(pending, _observe(epoch: 'ep-new'));
    expect(reset.state, PendingRequestState.unknown);
    expect(reset.error, 'QUEUE_RESET');

    final late = await repo.resolvePending(
      pending,
      _observe(
        jobs: [
          _job(
            requestId,
            RemoteActions.send,
            RemoteJobStates.claimed,
            updated: 1,
          ),
        ],
      ),
    );
    expect(late.state, PendingRequestState.unknown);
    expect(late.error, 'QUEUE_RESET');
    expect(late.job, isNull);
    final stored = await db.loadPending(repo.baseUrl, 'alice', requestId);
    expect(stored?.state, PendingRequestState.unknown);
    expect(stored?.error, 'QUEUE_RESET');
    expect(StRepository.blocksNewRequest(stored!), isTrue);
    expect(client.recoveryCalls, 0);
    await db.close();
  });

  test('插件升级不匹配后的 unknown 不被旧版本 observe 复活', () async {
    final db = await AppDb.open(path: inMemoryDatabasePath);
    final client = _RecoveryClient();
    final repo = StRepository(client: client, db: db, account: 'alice');
    final requestId = generateRequestId();
    final pending = _pending(
      requestId: requestId,
      action: RemoteActions.send,
      state: PendingRequestState.sent,
      job: _job(
        requestId,
        RemoteActions.send,
        RemoteJobStates.claimed,
        updated: 1,
      ),
    );
    await db.savePending(repo.baseUrl, 'alice', pending);

    final mismatch = await repo.resolvePending(
      pending,
      _observe(serverVersion: '0.1.23'),
    );
    expect(mismatch.state, PendingRequestState.unknown);
    expect(mismatch.error, 'VERSION_MISMATCH');

    final late = await repo.resolvePending(
      pending,
      _observe(
        serverVersion: '0.1.22',
        jobs: [
          _job(requestId, RemoteActions.send, RemoteJobStates.done, updated: 9),
        ],
      ),
    );
    expect(late.state, PendingRequestState.unknown);
    expect(late.error, 'VERSION_MISMATCH');
    expect(late.job?.state, RemoteJobStates.claimed);
    final stored = await db.loadPending(repo.baseUrl, 'alice', requestId);
    expect(stored?.state, PendingRequestState.unknown);
    expect(stored?.error, 'VERSION_MISMATCH');
    await db.close();
  });

  test('临时查无回执的 unknown 仍可在之后同作用域收到真实回执', () async {
    final db = await AppDb.open(path: inMemoryDatabasePath);
    final client = _RecoveryClient();
    final repo = StRepository(client: client, db: db, account: 'alice');
    final requestId = generateRequestId();
    final pending = _pending(
      requestId: requestId,
      action: RemoteActions.edit,
      state: PendingRequestState.queued,
    );
    await db.savePending(repo.baseUrl, 'alice', pending);

    final missing = await repo.resolvePending(pending, _observe());
    expect(missing.state, PendingRequestState.unknown);
    expect(missing.error, 'QUEUE_EXPIRED');

    client.recoveryJob = _job(
      requestId,
      RemoteActions.edit,
      RemoteJobStates.done,
      updated: 2,
    );
    final found = await repo.resolvePending(pending, _observe());
    expect(found.state, PendingRequestState.sent);
    expect(found.error, isEmpty);
    expect(found.job?.state, RemoteJobStates.done);
    expect(StRepository.blocksNewRequest(found), isFalse);
    await db.close();
  });

  test('已收到终态回执后 epoch 或插件版本变化不把结果改成 unknown', () async {
    final db = await AppDb.open(path: inMemoryDatabasePath);
    final client = _RecoveryClient();
    final repo = StRepository(client: client, db: db, account: 'alice');
    final requestId = generateRequestId();
    final pending = _pending(
      requestId: requestId,
      action: RemoteActions.send,
      state: PendingRequestState.sent,
      job: _job(
        requestId,
        RemoteActions.send,
        RemoteJobStates.done,
        updated: 4,
      ),
    );
    await db.savePending(repo.baseUrl, 'alice', pending);

    for (final lateScope in [
      _observe(epoch: 'ep-new'),
      _observe(serverVersion: '0.1.23'),
    ]) {
      final result = await repo.resolvePending(pending, lateScope);
      expect(result.state, PendingRequestState.sent);
      expect(result.error, isEmpty);
      expect(result.job?.state, RemoteJobStates.done);
      expect(result.job?.updated, 4);
      final stored = await db.loadPending(repo.baseUrl, 'alice', requestId);
      expect(stored?.state, PendingRequestState.sent);
      expect(stored?.job?.state, RemoteJobStates.done);
    }
    expect(client.recoveryCalls, 0);
    await db.close();
  });

  test('已收到终态回执后 recovery 异常、查无、不支持或错配不得把结果改成 unknown', () async {
    final db = await AppDb.open(path: inMemoryDatabasePath);
    final client = _RecoveryClient();
    final repo = StRepository(client: client, db: db, account: 'alice');
    final cases = <String, ({String action, void Function(String id) arrange})>{
      'QUEUE_RESET': (
        action: RemoteActions.send,
        arrange: (_) => client.recoveryFailure = const StException(
          StChannel.protocol,
          'QUEUE_RESET',
        ),
      ),
      '旧插件不支持 send 精确查询': (
        action: RemoteActions.send,
        arrange: (_) => client.recoveryFailure = const StException(
          StChannel.protocol,
          'REQUEST_CONFLICT',
        ),
      ),
      'send 精确查询查无任务': (
        action: RemoteActions.send,
        arrange: (_) => client.recoveryJob = null,
      ),
      '精确回执 requestId 错配': (
        action: RemoteActions.send,
        arrange: (id) => client.recoveryJob = _job(
          '$id-other',
          RemoteActions.send,
          RemoteJobStates.done,
          updated: 9,
        ),
      ),
      '精确回执 action 错配': (
        action: RemoteActions.edit,
        arrange: (id) => client.recoveryJob = _job(
          id,
          RemoteActions.roll,
          RemoteJobStates.done,
          updated: 9,
        ),
      ),
    };
    for (final entry in cases.entries) {
      client.recoveryFailure = null;
      client.recoveryJob = null;
      final requestId = generateRequestId();
      final action = entry.value.action;
      final terminalJob = _job(
        requestId,
        action,
        RemoteJobStates.done,
        updated: 4,
      );
      final pending = _pending(
        requestId: requestId,
        action: action,
        state: PendingRequestState.sent,
        job: terminalJob,
      );
      await db.savePending(repo.baseUrl, 'alice', pending);
      entry.value.arrange(requestId);

      final result = await repo.resolvePending(pending, _observe());
      expect(result.state, PendingRequestState.sent, reason: entry.key);
      expect(result.error, isEmpty, reason: entry.key);
      expect(result.job?.state, RemoteJobStates.done, reason: entry.key);
      expect(result.job?.updated, 4, reason: entry.key);
      expect(StRepository.blocksNewRequest(result), isFalse, reason: entry.key);
      final stored = await db.loadPending(repo.baseUrl, 'alice', requestId);
      expect(stored?.state, PendingRequestState.sent, reason: entry.key);
      expect(stored?.error, isEmpty, reason: entry.key);
      expect(stored?.job?.state, RemoteJobStates.done, reason: entry.key);
      expect(stored?.job?.updated, 4, reason: entry.key);
      expect(
        StRepository.blocksNewRequest(stored!),
        isFalse,
        reason: entry.key,
      );
    }
    await db.close();
  });
}
