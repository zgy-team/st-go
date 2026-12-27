import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/repository.dart';

/// 假插件 + 假登录：覆盖 pending_request 的发送与恢复路径。
class _FakeServer {
  late HttpServer _server;
  int enqueueCalls = 0;
  Map<String, Object?> lastEnqueue = {};
  String enqueueError = '';
  int enqueueHttpStatus = 409;
  Map<String, Object?> recoveryBody = {'job': null};
  int recoveryCalls = 0;

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> stop() => _server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    final body = await utf8.decoder.bind(req).join();
    if (path == '/csrf-token') {
      req.response.headers.set('set-cookie', 'sid=abc; Path=/; HttpOnly');
      req.response.write(jsonEncode({'token': 'tok-1'}));
    } else if (path == '/api/users/login') {
      req.response.headers.set('set-cookie', 'sid=abc; Path=/; HttpOnly');
      req.response.write(jsonEncode({'ok': true}));
    } else if (path == '/api/plugins/st-remote-poc/enqueue') {
      enqueueCalls++;
      lastEnqueue = (jsonDecode(body) as Map).cast<String, Object?>();
      if (enqueueError.isNotEmpty) {
        req.response.statusCode = enqueueHttpStatus;
        req.response.write(jsonEncode({'error': enqueueError}));
      } else {
        req.response.write(
          jsonEncode({
            'id': lastEnqueue['requestId'],
            'action': lastEnqueue['action'],
            'state': 'queued',
            'created': 1,
            'updated': 1,
            'reason': '',
            'steps': [],
          }),
        );
      }
    } else if (path == '/api/plugins/st-remote-poc/recovery-status') {
      recoveryCalls++;
      req.response.write(jsonEncode(recoveryBody));
    } else {
      req.response.statusCode = 404;
    }
    await req.response.close();
  }
}

const _target = RemoteTarget(avatar: 'alice.png', chat: 'chat1');

RemoteObserve _observe({
  String epoch = 'ep-1',
  List<RemoteJob> jobs = const [],
}) {
  return RemoteObserve(
    epoch: epoch,
    serverVersion: '0.1.22',
    online: true,
    ready: true,
    jobs: jobs,
  );
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('validateSendText 对齐插件 send 规则', () {
    expect(validateSendText('hi'), isNull);
    expect(validateSendText('  '), '消息不能为空');
    expect(validateSendText('x' * 4001), '消息太长了（最多 4000 字）');
    expect(validateSendText('/help'), contains('不能以 / 开头'));
    expect(validateSendText('第一行\n/第二行'), contains('不能以 / 开头'));
    expect(validateSendText('  /help'), contains('不能以 / 开头'));
    expect(validateSendText('a\u0000b'), '消息里有非法字符');
    expect(validateSendText('a\n/b'), contains('不能以 / 开头'));
    expect(validateSendText('a/ b'), isNull);
  });

  test('AppDb：pending_request 存取、按聊天列表、v1 库升级', () async {
    final db = await AppDb.open(path: inMemoryDatabasePath);
    final now = DateTime.now().millisecondsSinceEpoch;
    final p = PendingRequest(
      requestId: generateRequestId(),
      target: _target,
      action: RemoteActions.send,
      epoch: 'ep-1',
      state: PendingRequestState.queued,
      text: 'hello',
      createdAt: now,
      updatedAt: now,
    );
    await db.savePending('https://a.example', 'u', p);
    final loaded = await db.loadPending('https://a.example', 'u', p.requestId);
    expect(loaded, isNotNull);
    expect(loaded!.text, 'hello');
    expect(loaded.target, _target);
    expect(loaded.job, isNull);
    expect(await db.loadPending('https://b.example', 'u', p.requestId), isNull);
    expect(
      await db.listPending('https://a.example', 'u', 'alice.png', 'chat1'),
      hasLength(1),
    );
    expect(
      await db.listPending('https://a.example', 'u', 'bob.png', 'chat1'),
      isEmpty,
    );

    // 电脑页全服务器列表：新的在前、可限条数、按服务器隔离。
    final pLate = PendingRequest(
      requestId: generateRequestId(),
      target: const RemoteTarget(avatar: 'bob.png', chat: 'chat9'),
      action: RemoteActions.delete,
      epoch: 'ep-1',
      state: PendingRequestState.failed,
      error: 'WORKER_OFFLINE',
      createdAt: now + 10,
      updatedAt: now + 10,
    );
    await db.savePending('https://a.example', 'u', pLate);
    await db.savePending('https://b.example', 'u', p);
    final serverRows = await db.listPendingServer('https://a.example', 'u');
    // request_id 是主键：同 id 换个服务器保存会整体搬家，不是两条。
    expect(serverRows.map((r) => r.requestId), [pLate.requestId]);
    expect(serverRows.single.job, isNull);
    expect(
      (await db.listPendingServer(
        'https://b.example',
        'u',
      )).map((r) => r.requestId),
      [p.requestId],
    );
    // 再插一条老的，确认新的在前。
    final pOld = PendingRequest(
      requestId: generateRequestId(),
      target: _target,
      action: RemoteActions.send,
      epoch: 'ep-1',
      state: PendingRequestState.sent,
      text: 'old',
      createdAt: now - 10,
      updatedAt: now - 10,
    );
    await db.savePending('https://a.example', 'u', pOld);
    expect(
      (await db.listPendingServer(
        'https://a.example',
        'u',
      )).map((r) => r.requestId),
      [pLate.requestId, pOld.requestId],
    );
    expect(
      (await db.listPendingServer(
        'https://a.example',
        'u',
        limit: 1,
      )).map((r) => r.requestId),
      [pLate.requestId],
    );
    expect(await db.listPendingServer('https://c.example', 'u'), isEmpty);
    await db.close();

    // v1 旧库（没有 pending_request 表）打开后自动升级到 v2。
    final dir = Directory.systemTemp.createTempSync('stgo_pending_');
    final path = '${dir.path}/v1.db';
    final old = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, version) async {
          await db.execute(
            'CREATE TABLE kv(key TEXT PRIMARY KEY, json TEXT NOT NULL, fetched_at INTEGER NOT NULL)',
          );
        },
      ),
    );
    await old.close();
    final upgraded = await AppDb.open(path: path);
    final p2 = PendingRequest(
      requestId: generateRequestId(),
      target: _target,
      action: RemoteActions.send,
      epoch: 'ep-1',
      state: PendingRequestState.queued,
      text: 'v1 升级',
      createdAt: now,
      updatedAt: now,
    );
    await upgraded.savePending('https://a.example', 'u', p2);
    expect(
      (await upgraded.loadPending(
        'https://a.example',
        'u',
        p2.requestId,
      ))?.text,
      'v1 升级',
    );
    await upgraded.close();
    dir.deleteSync(recursive: true);
  });

  test('sendPending：先落 queued 再 enqueue，成功后 sent 且 job.id=requestId', () async {
    final server = _FakeServer();
    await server.start();
    final db = await AppDb.open(path: inMemoryDatabasePath);
    final client = SillyTavernClient(baseUrl: server.baseUrl);
    await client.login(handle: 'u', password: 'p');
    final repo = StRepository(client: client, db: db, account: 'u');

    final p = await repo.sendPending(
      target: _target,
      text: '你好',
      epoch: 'ep-1',
    );
    expect(server.enqueueCalls, 1);
    expect(server.lastEnqueue['requestId'], p.requestId);
    expect(server.lastEnqueue['text'], '你好');
    expect(server.lastEnqueue['action'], 'send');
    expect((server.lastEnqueue['target'] as Map)['chat'], 'chat1');
    expect(p.state, PendingRequestState.sent);
    expect(p.job?.id, p.requestId);
    expect(p.job?.state, 'queued');
    expect(isValidRequestId(p.requestId), isTrue);

    final stored = await db.loadPending(server.baseUrl, 'u', p.requestId);
    expect(stored?.state, PendingRequestState.sent);

    await server.stop();
    await db.close();
  });

  test('sendPending：enqueue 409 失败落 failed，错误码保留且只调一次', () async {
    final server = _FakeServer()..enqueueError = 'WORKER_OFFLINE';
    await server.start();
    final db = await AppDb.open(path: inMemoryDatabasePath);
    final client = SillyTavernClient(baseUrl: server.baseUrl);
    await client.login(handle: 'u', password: 'p');
    final repo = StRepository(client: client, db: db, account: 'u');

    await expectLater(
      repo.sendPending(target: _target, text: '你好', epoch: 'ep-1'),
      throwsA(
        isA<StException>().having((e) => e.code, 'code', 'WORKER_OFFLINE'),
      ),
    );
    expect(server.enqueueCalls, 1);
    final rows = await db.listPending(
      server.baseUrl,
      'u',
      'alice.png',
      'chat1',
    );
    expect(rows, hasLength(1));
    expect(rows.single.state, PendingRequestState.failed);
    expect(rows.single.error, 'WORKER_OFFLINE');

    // 本地校验不通过时连 enqueue 都不调，也不留记录。
    await expectLater(
      repo.sendPending(target: _target, text: '/help', epoch: 'ep-1'),
      throwsA(
        isA<StException>().having((e) => e.code, 'code', 'INVALID_MESSAGE'),
      ),
    );
    expect(server.enqueueCalls, 1);

    await server.stop();
    await db.close();
  });

  test(
    'sendPending：enqueue 5xx/408 JSON 错误体落 unconfirmed，不抛错且保留原 ID',
    () async {
      for (final status in [500, 502, 503, 504, 408]) {
        final server = _FakeServer()
          ..enqueueError = 'INTERNAL_ERROR'
          ..enqueueHttpStatus = status;
        await server.start();
        final db = await AppDb.open(path: inMemoryDatabasePath);
        final client = SillyTavernClient(baseUrl: server.baseUrl);
        await client.login(handle: 'u', password: 'p');
        final repo = StRepository(client: client, db: db, account: 'u');

        final p = await repo.sendPending(
          target: _target,
          text: '可能已执行',
          epoch: 'ep-1',
        );
        expect(
          p.state,
          PendingRequestState.unconfirmed,
          reason: 'HTTP $status',
        );
        expect(p.error, 'HTTP', reason: 'HTTP $status');
        expect(p.job, isNull, reason: 'HTTP $status');
        expect(server.enqueueCalls, 1, reason: 'HTTP $status');
        expect(server.lastEnqueue['requestId'], p.requestId);

        final rows = await db.listPending(
          server.baseUrl,
          'u',
          'alice.png',
          'chat1',
        );
        expect(rows, hasLength(1), reason: 'HTTP $status');
        expect(rows.single.requestId, p.requestId);
        expect(rows.single.state, PendingRequestState.unconfirmed);
        expect(rows.single.job, isNull);

        // 原 ID 尚未核对前仍阻塞新发送，不能释放后自动重发造成重复写入。
        await expectLater(
          repo.sendPending(target: _target, text: '重复点击', epoch: 'ep-1'),
          throwsA(
            isA<StException>()
                .having((e) => e.channel, 'channel', StChannel.protocol)
                .having((e) => e.code, 'code', 'PENDING_UNRESOLVED'),
          ),
          reason: 'HTTP $status',
        );
        expect(server.enqueueCalls, 1, reason: 'HTTP $status');

        await server.stop();
        await db.close();
      }
    },
  );

  test('resolvePending：epoch 变了 → unknown，不自动重发', () async {
    final server = _FakeServer();
    await server.start();
    final db = await AppDb.open(path: inMemoryDatabasePath);
    final client = SillyTavernClient(baseUrl: server.baseUrl);
    final repo = StRepository(client: client, db: db, account: 'u');
    final now = DateTime.now().millisecondsSinceEpoch;
    final pending = PendingRequest(
      requestId: generateRequestId(),
      target: _target,
      action: RemoteActions.send,
      epoch: 'ep-old',
      state: PendingRequestState.queued,
      text: 'hi',
      createdAt: now,
      updatedAt: now,
    );
    await db.savePending(server.baseUrl, 'u', pending);

    final resolved = await repo.resolvePending(
      pending,
      _observe(epoch: 'ep-new'),
    );
    expect(resolved.state, PendingRequestState.unknown);
    expect(resolved.error, 'QUEUE_RESET');
    expect(server.enqueueCalls, 0);
    expect(server.recoveryCalls, 0);
    final stored = await db.loadPending(server.baseUrl, 'u', pending.requestId);
    expect(stored?.state, PendingRequestState.unknown);

    await server.stop();
    await db.close();
  });

  test(
    'resolvePending：send 从 observe.jobs 按 id 找回任务，不走 recovery-status',
    () async {
      final server = _FakeServer();
      await server.start();
      final db = await AppDb.open(path: inMemoryDatabasePath);
      final client = SillyTavernClient(baseUrl: server.baseUrl);
      final repo = StRepository(client: client, db: db, account: 'u');
      final now = DateTime.now().millisecondsSinceEpoch;
      final requestId = generateRequestId();
      final pending = PendingRequest(
        requestId: requestId,
        target: _target,
        action: RemoteActions.send,
        epoch: 'ep-1',
        state: PendingRequestState.sent,
        text: 'hi',
        createdAt: now,
        updatedAt: now,
      );

      final resolved = await repo.resolvePending(
        pending,
        _observe(
          jobs: [
            RemoteJob(id: requestId, action: 'send', state: 'done', updated: 2),
          ],
        ),
      );
      expect(resolved.state, PendingRequestState.sent);
      expect(resolved.job?.state, 'done');
      expect(server.recoveryCalls, 0);

      final stored = await db.loadPending(server.baseUrl, 'u', requestId);
      expect(stored?.job?.state, 'done');

      await server.stop();
      await db.close();
    },
  );
  test('resolvePending：非 send 精确回执 requestId 不匹配 → unknown，不解除占用', () async {
    final server = _FakeServer();
    await server.start();
    final db = await AppDb.open(path: inMemoryDatabasePath);
    final client = SillyTavernClient(baseUrl: server.baseUrl);
    final repo = StRepository(client: client, db: db, account: 'u');
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final action in [
      RemoteActions.edit,
      RemoteActions.delete,
      RemoteActions.roll,
      RemoteActions.tag,
      RemoteActions.switchChat,
    ]) {
      final requestId = generateRequestId();
      final pending = PendingRequest(
        requestId: requestId,
        target: _target,
        action: action,
        epoch: 'ep-1',
        state: PendingRequestState.queued,
        text: 'synthetic',
        createdAt: now,
        updatedAt: now,
      );
      await db.savePending(server.baseUrl, 'u', pending);
      server.recoveryBody = {
        'job': {
          'id': 'other-$requestId',
          'action': action,
          'state': 'done',
          'created': 1,
          'updated': 2,
          'reason': '',
          'steps': [],
        },
      };

      final resolved = await repo.resolvePending(pending, _observe());

      expect(resolved.state, PendingRequestState.unknown, reason: action);
      expect(resolved.error, 'RECOVERY_UNSUPPORTED', reason: action);
      expect(resolved.job, isNull, reason: action);
      expect(
        StRepository.blocksNewRequest(resolved),
        isTrue,
        reason: '$action 错配回执不能释放新写入',
      );
      final stored = await db.loadPending(server.baseUrl, 'u', requestId);
      expect(stored?.state, PendingRequestState.unknown, reason: action);
      expect(stored?.job, isNull, reason: action);
    }
    expect(server.recoveryCalls, 5);
    expect(server.enqueueCalls, 0);
    await server.stop();
    await db.close();
  });

  test('resolvePending：非 send 精确回执 action 不匹配 → unknown，不采用别的动作', () async {
    final server = _FakeServer();
    await server.start();
    final db = await AppDb.open(path: inMemoryDatabasePath);
    final client = SillyTavernClient(baseUrl: server.baseUrl);
    final repo = StRepository(client: client, db: db, account: 'u');
    final now = DateTime.now().millisecondsSinceEpoch;
    final pending = PendingRequest(
      requestId: generateRequestId(),
      target: _target,
      action: RemoteActions.edit,
      epoch: 'ep-1',
      state: PendingRequestState.queued,
      text: 'synthetic edit',
      createdAt: now,
      updatedAt: now,
    );
    await db.savePending(server.baseUrl, 'u', pending);
    server.recoveryBody = {
      'job': {
        'id': pending.requestId,
        'action': RemoteActions.delete,
        'state': 'done',
        'created': 1,
        'updated': 2,
        'reason': '',
        'steps': [],
      },
    };

    final resolved = await repo.resolvePending(pending, _observe());

    expect(resolved.state, PendingRequestState.unknown);
    expect(resolved.error, 'RECOVERY_UNSUPPORTED');
    expect(resolved.job, isNull);
    expect(server.recoveryCalls, 1);
    await server.stop();
    await db.close();
  });

  test('resolvePending：非 send 精确回执 id 与 action 均匹配时正常核对', () async {
    final server = _FakeServer();
    await server.start();
    final db = await AppDb.open(path: inMemoryDatabasePath);
    final client = SillyTavernClient(baseUrl: server.baseUrl);
    final repo = StRepository(client: client, db: db, account: 'u');
    final now = DateTime.now().millisecondsSinceEpoch;
    final pending = PendingRequest(
      requestId: generateRequestId(),
      target: _target,
      action: RemoteActions.edit,
      epoch: 'ep-1',
      state: PendingRequestState.queued,
      text: 'synthetic edit',
      createdAt: now,
      updatedAt: now,
    );
    await db.savePending(server.baseUrl, 'u', pending);
    server.recoveryBody = {
      'job': {
        'id': pending.requestId,
        'action': RemoteActions.edit,
        'state': 'done',
        'created': 1,
        'updated': 2,
        'reason': '',
        'steps': [],
      },
    };

    final resolved = await repo.resolvePending(pending, _observe());

    expect(resolved.state, PendingRequestState.sent);
    expect(resolved.error, isEmpty);
    expect(resolved.job?.id, pending.requestId);
    expect(resolved.job?.action, RemoteActions.edit);
    expect(resolved.job?.state, 'done');
    expect(StRepository.blocksNewRequest(resolved), isFalse);
    expect(server.recoveryCalls, 1);
    await server.stop();
    await db.close();
  });
  test('enqueuePending：edit/delete/roll 带 ref 入队，本地校验不发网络', () async {
    final server = _FakeServer();
    await server.start();
    final db = await AppDb.open(path: inMemoryDatabasePath);
    final client = SillyTavernClient(baseUrl: server.baseUrl);
    await client.login(handle: 'u', password: 'p');
    final repo = StRepository(client: client, db: db, account: 'u');
    const ref = FloorRef(
      index: 1,
      sendDate: '2025-12-24T12:00:01',
      swipeId: 0,
      isUser: false,
      contentVersion: 'abc12345',
    );

    const deleteTarget = RemoteTarget(avatar: 'alice.png', chat: 'chat-del');
    const editTarget = RemoteTarget(avatar: 'alice.png', chat: 'chat-edit');
    const rollTarget = RemoteTarget(avatar: 'alice.png', chat: 'chat-roll');
    final deleted = await repo.enqueuePending(
      target: deleteTarget,
      action: RemoteActions.delete,
      epoch: 'ep-1',
      ref: ref,
    );
    expect(server.lastEnqueue['action'], 'delete');
    expect((server.lastEnqueue['ref'] as Map)['index'], 1);
    expect((server.lastEnqueue['ref'] as Map)['sendDate'], ref.sendDate);
    expect(server.lastEnqueue.containsKey('text'), isFalse);
    expect(deleted.state, PendingRequestState.sent);

    final edited = await repo.enqueuePending(
      target: editTarget,
      action: RemoteActions.edit,
      epoch: 'ep-1',
      text: '新内容',
      ref: ref,
    );
    expect(server.lastEnqueue['action'], 'edit');
    expect(server.lastEnqueue['text'], '新内容');
    expect(edited.state, PendingRequestState.sent);

    final rolled = await repo.enqueuePending(
      target: rollTarget,
      action: RemoteActions.roll,
      epoch: 'ep-1',
      ref: ref,
    );
    expect(server.lastEnqueue['action'], 'roll');
    expect(rolled.job?.id, rolled.requestId);
    final calls = server.enqueueCalls;

    Future<void> rejected(Future<Object?> f) => expectLater(
      f,
      throwsA(
        isA<StException>().having((e) => e.code, 'code', 'INVALID_MESSAGE'),
      ),
    );
    await rejected(
      repo.enqueuePending(
        target: _target,
        action: RemoteActions.delete,
        epoch: 'ep-1',
      ),
    );
    await rejected(
      repo.enqueuePending(
        target: _target,
        action: RemoteActions.edit,
        epoch: 'ep-1',
        text: 'x' * 20001,
        ref: ref,
      ),
    );
    await rejected(
      repo.enqueuePending(
        target: _target,
        action: RemoteActions.switchChat,
        epoch: 'ep-1',
      ),
    );
    expect(server.enqueueCalls, calls);

    await server.stop();
    await db.close();
  });
}
