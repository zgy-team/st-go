import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/reader_style.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/core/session_store.dart';
import 'package:st_go/state/providers.dart';

/// 假酒馆 + 假插件：覆盖账号隔离、幂等发送与二维码核对路径。
class _FakeServer {
  late HttpServer _server;

  int enqueueCalls = 0;
  Map<String, Object?> lastEnqueue = {};
  int enqueueHttpStatus = 0;
  bool enqueueBadBody = false;
  Duration enqueueDelay = Duration.zero;

  int recoveryCalls = 0;
  Map<String, Object?>? recoveryJob;
  int recoveryHttpStatus = 0;
  String recoveryErrorCode = 'REQUEST_CONFLICT';

  int chatGetCalls = 0;
  String chatReply = '默认回复';
  Duration chatDelay = Duration.zero;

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
    } else if (path == '/api/characters/all') {
      req.response.write(
        jsonEncode([
          {
            'avatar': 'alice.png',
            'name': 'Alice',
            'chat': 'chat1',
            'date_last_chat': 1700000000000,
            'chat_size': 12,
            'tags': ['t1'],
            'fav': false,
            'data': {
              'creator': 'me',
              'character_version': '1.0',
              'extensions': {'fav': false},
            },
          },
        ]),
      );
    } else if (path == '/api/characters/chats') {
      req.response.write(
        jsonEncode([
          {
            'file_id': 'chat1',
            'file_name': 'chat1.jsonl',
            'file_size': '120B',
            'chat_items': 1,
            'mes': chatReply,
            'last_mes': 1700000000001,
          },
        ]),
      );
    } else if (path == '/api/chats/get') {
      chatGetCalls++;
      if (chatDelay > Duration.zero) await Future<void>.delayed(chatDelay);
      final reply = chatReply;
      req.response.write(
        jsonEncode([
          {
            'user_name': 'u',
            'character_name': 'Alice',
            'chat_metadata': <String, Object?>{},
          },
          {
            'name': 'Alice',
            'is_user': false,
            'send_date': '2026-12-24 22:00',
            'mes': reply,
            'swipe_id': 0,
            'swipes': [reply],
            'extra': <String, Object?>{},
          },
        ]),
      );
    } else if (path == '/api/plugins/st-remote-poc/enqueue') {
      enqueueCalls++;
      lastEnqueue = (jsonDecode(body) as Map).cast<String, Object?>();
      if (enqueueDelay > Duration.zero) {
        await Future<void>.delayed(enqueueDelay);
      }
      if (enqueueBadBody) {
        req.response.write('not-json');
      } else if (enqueueHttpStatus != 0) {
        req.response.statusCode = enqueueHttpStatus;
        req.response.write('upstream failure');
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
      if (recoveryHttpStatus != 0) {
        req.response.statusCode = recoveryHttpStatus;
        req.response.write(jsonEncode({'error': recoveryErrorCode}));
      } else {
        req.response.write(jsonEncode({'job': recoveryJob}));
      }
    } else {
      req.response.statusCode = 404;
    }
    await req.response.close();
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

const _target = RemoteTarget(avatar: 'alice.png', chat: 'chat1');

Future<({_FakeServer server, SillyTavernClient client, AppDb db})>
_setup() async {
  final server = _FakeServer();
  await server.start();
  final client = SillyTavernClient(baseUrl: server.baseUrl);
  await client.login(handle: 'u', password: 'p');
  final db = await AppDb.open(path: inMemoryDatabasePath);
  return (server: server, client: client, db: db);
}

class _NoopSecure implements SecureKeyValueStore {
  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String value) async {}

  @override
  Future<void> delete(String key) async {}
}

class _FailingSecure implements SecureKeyValueStore {
  @override
  Future<String?> read(String key) async => throw StateError('safe store down');

  @override
  Future<void> write(String key, String value) async =>
      throw StateError('safe store down');

  @override
  Future<void> delete(String key) async => throw StateError('safe store down');
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('v3 旧库升级：快照/待定/草稿/KV 均不归属任何真实账号', () async {
    final dir = await Directory.systemTemp.createTemp('stgo_scope_v3_');
    final path = p.join(dir.path, 'v3.db');
    final old = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 3,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE snapshots(
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              base_url TEXT NOT NULL,
              avatar TEXT NOT NULL,
              chat_file TEXT NOT NULL,
              fetched_at INTEGER NOT NULL,
              UNIQUE(base_url, avatar, chat_file)
            )''');
          await db.execute('''
            CREATE TABLE messages(
              snapshot_id INTEGER NOT NULL,
              idx INTEGER NOT NULL,
              payload TEXT NOT NULL,
              PRIMARY KEY(snapshot_id, idx)
            )''');
          await db.execute('''
            CREATE TABLE kv(
              key TEXT PRIMARY KEY,
              json TEXT NOT NULL,
              fetched_at INTEGER NOT NULL
            )''');
          await db.execute('''
            CREATE TABLE pending_request(
              request_id TEXT PRIMARY KEY,
              base_url TEXT NOT NULL,
              avatar TEXT NOT NULL,
              chat TEXT NOT NULL,
              action TEXT NOT NULL,
              text TEXT NOT NULL,
              epoch TEXT NOT NULL,
              state TEXT NOT NULL,
              job_json TEXT,
              error TEXT NOT NULL DEFAULT '',
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )''');
          await db.execute('''
            CREATE TABLE draft(
              base_url TEXT NOT NULL,
              avatar TEXT NOT NULL,
              chat TEXT NOT NULL,
              text TEXT NOT NULL,
              updated_at INTEGER NOT NULL,
              PRIMARY KEY(base_url, avatar, chat)
            )''');
        },
      ),
    );
    const base = 'https://a.example';
    final sid = await old.insert('snapshots', {
      'base_url': base,
      'avatar': 'a.png',
      'chat_file': 'c1',
      'fetched_at': 10,
    });
    await old.insert('messages', {
      'snapshot_id': sid,
      'idx': 0,
      'payload': jsonEncode({
        'name': 'Old',
        'is_user': false,
        'send_date': 'd',
        'mes': '旧聊天内容',
        'swipe_id': 0,
      }),
    });
    await old.insert('kv', {
      'key': 'chars|$base|u',
      'json': jsonEncode([]),
      'fetched_at': 10,
    });
    await old.insert('draft', {
      'base_url': base,
      'avatar': 'a.png',
      'chat': 'c1',
      'text': '旧账号不明草稿',
      'updated_at': 1,
    });
    await old.insert('pending_request', {
      'request_id': 'legacyreq',
      'base_url': base,
      'avatar': 'a.png',
      'chat': 'c1',
      'action': 'send',
      'text': '旧请求',
      'epoch': 'ep',
      'state': 'queued',
      'job_json': null,
      'error': '',
      'created_at': 1,
      'updated_at': 2,
    });
    await old.close();

    final db = await AppDb.open(path: path);
    // 任何真实账号都读不到账号不明的旧数据。
    expect(await db.loadSnapshot(base, 'u', 'a.png', 'c1'), isNull);
    expect(await db.loadKv('chars|$base|u', account: 'u'), isNull);
    expect(await db.loadDraft(base, 'u', 'a.png', 'c1'), isNull);
    expect(await db.listPendingServer(base, 'u'), isEmpty);
    expect(await db.loadPending(base, 'u', 'legacyreq'), isNull);
    // 旧数据保留在空账号桶里，未静默删除或归给下一个登录者。
    expect(await db.loadKv('chars|$base|u', account: ''), isNotNull);
    final legacy = await db.loadPending(base, '', 'legacyreq');
    expect(legacy?.requestId, 'legacyreq');

    await db.saveDraft(base, 'u', 'a.png', 'c1', '新草稿');
    expect((await db.loadDraft(base, 'u', 'a.png', 'c1'))?.text, '新草稿');
    expect(await db.loadPending(base, 'w', 'legacyreq'), isNull);
    await db.close();
  });

  test('同服务器 A/B 账号：草稿、快照、角色缓存与待定请求互不串', () async {
    final env = await _setup();
    addTearDown(env.server.stop);
    addTearDown(env.db.close);
    final base = env.server.baseUrl;
    final repoA = StRepository(client: env.client, db: env.db, account: 'a');
    final repoB = StRepository(client: env.client, db: env.db, account: 'b');

    await repoA.saveDraft('alice.png', 'chat1', 'A 草稿');
    await repoB.saveDraft('alice.png', 'chat1', 'B 草稿');
    expect((await repoA.loadDraft('alice.png', 'chat1'))?.text, 'A 草稿');
    expect((await repoB.loadDraft('alice.png', 'chat1'))?.text, 'B 草稿');
    await repoA.deleteDraft('alice.png', 'chat1');
    expect(await repoA.loadDraft('alice.png', 'chat1'), isNull);
    expect((await repoB.loadDraft('alice.png', 'chat1'))?.text, 'B 草稿');

    env.server.chatReply = 'A 的快照';
    await repoA.fetchChat('alice.png', 'chat1');
    env.server.chatReply = 'B 的快照';
    await repoB.fetchChat('alice.png', 'chat1');
    expect(
      (await repoA.cachedChat('alice.png', 'chat1'))!.messages.single.mes,
      'A 的快照',
    );
    expect(
      (await repoB.cachedChat('alice.png', 'chat1'))!.messages.single.mes,
      'B 的快照',
    );

    await repoA.loadCharacters();
    expect(await env.db.loadKv('chars|$base|a', account: 'a'), isNotNull);
    expect(await env.db.loadKv('chars|$base|a', account: 'b'), isNull);

    await repoA.enqueuePending(
      target: _target,
      action: RemoteActions.send,
      epoch: 'ep-1',
      text: 'A 发消息',
      serverVersion: '0.1.22',
    );
    expect(await repoB.listPendingForTarget('alice.png', 'chat1'), isEmpty);
    await repoB.enqueuePending(
      target: _target,
      action: RemoteActions.send,
      epoch: 'ep-1',
      text: 'B 发消息',
      serverVersion: '0.1.22',
    );
    expect(env.server.enqueueCalls, 2);
    expect((await repoA.listPendingForTarget('alice.png', 'chat1')).length, 1);
    expect((await repoB.listPendingForTarget('alice.png', 'chat1')).length, 1);
    expect(env.server.lastEnqueue['text'], 'B 发消息');
  });

  test('发送结果未知保留原 ID 并阻塞重复发送，对账终态后释放', () async {
    final env = await _setup();
    addTearDown(env.server.stop);
    addTearDown(env.db.close);
    final repo = StRepository(client: env.client, db: env.db, account: 'a');

    // 明确拒绝才落 failed 并释放。
    env.server.enqueueHttpStatus = 409;
    // 409 无协议错误体时按网络 HTTP 4xx 明确拒绝处理。
    await expectLater(
      repo.sendPending(
        target: _target,
        text: '拒绝',
        epoch: 'ep-1',
        serverVersion: '0.1.22',
      ),
      throwsA(isA<StException>()),
    );
    env.server.enqueueHttpStatus = 500;
    var rows = await repo.listPendingForTarget('alice.png', 'chat1');
    expect(rows.length, 1);
    expect(rows.single.state, PendingRequestState.failed);
    expect(rows.single.error, 'HTTP');

    // 5xx 结果未知：不抛错，落 unconfirmed，保留原 ID。
    final unconfirmed = await repo.sendPending(
      target: _target,
      text: '可能已执行',
      epoch: 'ep-1',
      serverVersion: '0.1.22',
    );
    expect(unconfirmed.state, PendingRequestState.unconfirmed);
    expect(unconfirmed.error, 'HTTP');
    final reqId = env.server.lastEnqueue['requestId'] as String;
    expect(unconfirmed.requestId, reqId);
    expect(env.server.enqueueCalls, 2);

    // 未核对前再点发送：本地拒绝，绝不复用或新建请求。
    await expectLater(
      repo.sendPending(
        target: _target,
        text: '重复点击',
        epoch: 'ep-1',
        serverVersion: '0.1.22',
      ),
      throwsA(
        isA<StException>()
            .having((e) => e.channel, 'channel', StChannel.protocol)
            .having((e) => e.code, 'code', 'PENDING_UNRESOLVED'),
      ),
    );
    expect(env.server.enqueueCalls, 2);

    // 200 但响应损坏也属于结果未知。
    env.server.enqueueHttpStatus = 0;
    env.server.enqueueBadBody = true;
    final resolved0 = await repo.resolvePending(
      unconfirmed,
      _observe(
        jobs: [RemoteJob(id: reqId, action: 'send', state: 'done', updated: 2)],
      ),
    );
    expect(resolved0.state, PendingRequestState.sent);
    expect(resolved0.job?.state, 'done');
    expect(StRepository.blocksNewRequest(resolved0), isFalse);

    final bad = await repo.sendPending(
      target: _target,
      text: '响应损坏',
      epoch: 'ep-1',
      serverVersion: '0.1.22',
    );
    expect(bad.state, PendingRequestState.unconfirmed);
    expect(bad.error, 'BAD_RESPONSE');
    expect(env.server.enqueueCalls, 3);
    await repo.resolvePending(
      bad,
      _observe(
        jobs: [
          RemoteJob(
            id: bad.requestId,
            action: 'send',
            state: 'done',
            updated: 3,
          ),
        ],
      ),
    );

    // 终态后释放，下一次请求正常入队。
    env.server.enqueueBadBody = false;
    final next = await repo.sendPending(
      target: _target,
      text: '新请求',
      epoch: 'ep-1',
      serverVersion: '0.1.22',
    );
    expect(next.state, PendingRequestState.sent);
    expect(env.server.enqueueCalls, 4);
  });

  test('observe 版本变化或查无回执：标记待人工核对，不自动重发', () async {
    final env = await _setup();
    addTearDown(env.server.stop);
    addTearDown(env.db.close);
    final repo = StRepository(client: env.client, db: env.db, account: 'a');
    env.server.enqueueHttpStatus = 503;
    final pending = await repo.sendPending(
      target: _target,
      text: '结果未知',
      epoch: 'ep-1',
      serverVersion: '0.1.22',
    );
    expect(env.server.enqueueCalls, 1);
    final versionChanged = await repo.resolvePending(
      pending,
      _observe(
        serverVersion: '0.1.23',
        jobs: [
          RemoteJob(
            id: pending.requestId,
            action: 'send',
            state: 'done',
            updated: 9,
          ),
        ],
      ),
    );
    expect(versionChanged.state, PendingRequestState.unknown);
    expect(versionChanged.error, 'VERSION_MISMATCH');
    expect(env.server.enqueueCalls, 1);
    final stored = await repo.listPendingForTarget('alice.png', 'chat1');
    expect(stored.single.state, PendingRequestState.unknown);

    // epoch 重置同理，即使电脑端有同 ID 的旧任务也不认。
    final other = await _setup();
    addTearDown(other.server.stop);
    addTearDown(other.db.close);
    final repo2 = StRepository(
      client: other.client,
      db: other.db,
      account: 'a',
    );
    other.server.enqueueHttpStatus = 503;
    final p2 = await repo2.sendPending(
      target: _target,
      text: '旧时代',
      epoch: 'ep-1',
      serverVersion: '0.1.22',
    );
    final reset = await repo2.resolvePending(
      p2,
      _observe(
        epoch: 'ep-2',
        jobs: [
          RemoteJob(
            id: p2.requestId,
            action: 'send',
            state: 'done',
            updated: 9,
          ),
        ],
      ),
    );
    expect(reset.state, PendingRequestState.unknown);
    expect(reset.error, 'QUEUE_RESET');
    expect(other.server.enqueueCalls, 1);
  });

  test('非 send 请求经 recovery-status 对账，查不到不当成未执行', () async {
    final env = await _setup();
    addTearDown(env.server.stop);
    addTearDown(env.db.close);
    final repo = StRepository(client: env.client, db: env.db, account: 'a');
    const ref = FloorRef(
      index: 1,
      sendDate: 'd',
      swipeId: 0,
      isUser: false,
      contentVersion: 'cv1',
    );
    env.server.enqueueHttpStatus = 408;
    final pending = await repo.enqueuePending(
      target: _target,
      action: RemoteActions.edit,
      epoch: 'ep-1',
      text: '编辑正文',
      ref: ref,
      serverVersion: '0.1.22',
    );
    expect(pending.state, PendingRequestState.unconfirmed);
    expect(pending.error, 'HTTP');
    expect(env.server.enqueueCalls, 1);

    env.server.recoveryJob = RemoteJob(
      id: pending.requestId,
      action: 'edit',
      state: 'replied',
      updated: 5,
    ).toJson();
    final found = await repo.resolvePending(pending, _observe());
    expect(env.server.recoveryCalls, 1);
    expect(found.state, PendingRequestState.sent);
    expect(found.job?.state, 'replied');
    expect(StRepository.blocksNewRequest(found), isTrue);

    // 第二个不同聊天的请求，recovery-status 明确说没见过。
    const target2 = RemoteTarget(avatar: 'alice.png', chat: 'chat2');
    env.server.enqueueHttpStatus = 408;
    final missing = await repo.enqueuePending(
      target: target2,
      action: RemoteActions.edit,
      epoch: 'ep-1',
      text: '另一个编辑',
      ref: ref,
      serverVersion: '0.1.22',
    );
    env.server.recoveryJob = null;
    final unresolved = await repo.resolvePending(missing, _observe());
    expect(env.server.recoveryCalls, 2);
    expect(unresolved.state, PendingRequestState.unknown);
    expect(unresolved.error, 'QUEUE_EXPIRED');
    expect(env.server.enqueueCalls, 2);
  });

  test('并发连点只发起一次网络请求，第二个本地拒绝', () async {
    final env = await _setup();
    addTearDown(env.server.stop);
    addTearDown(env.db.close);
    final repo = StRepository(client: env.client, db: env.db, account: 'a');
    env.server.enqueueDelay = const Duration(milliseconds: 150);
    final first = repo.sendPending(
      target: _target,
      text: '连点',
      epoch: 'ep-1',
      serverVersion: '0.1.22',
    );
    Object? secondError;
    final second = repo
        .sendPending(
          target: _target,
          text: '连点',
          epoch: 'ep-1',
          serverVersion: '0.1.22',
        )
        .then<PendingRequest?>(
          (p) => p,
          onError: (Object e) {
            secondError = e;
            return null;
          },
        );
    final results = await Future.wait([first, second]);
    expect(results[0]?.state, PendingRequestState.sent);
    expect(results[1], isNull);
    expect(env.server.enqueueCalls, 1);
    expect(
      secondError,
      isA<StException>().having((e) => e.code, 'code', 'PENDING_UNRESOLVED'),
    );
  });

  test('迟到的快照响应只写入发起时账号，不覆盖另一账号缓存', () async {
    final env = await _setup();
    addTearDown(env.server.stop);
    addTearDown(env.db.close);
    final repoA = StRepository(client: env.client, db: env.db, account: 'a');
    final repoB = StRepository(client: env.client, db: env.db, account: 'b');

    env.server.chatReply = 'B 旧快照';
    await repoB.fetchChat('alice.png', 'chat1');

    env.server.chatReply = 'A 新快照';
    env.server.chatDelay = const Duration(milliseconds: 250);
    final pendingA = repoA.fetchChat('alice.png', 'chat1');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    // A 的网络请求尚未返回：A 无缓存，B 的缓存不被触碰。
    expect(await repoA.cachedChat('alice.png', 'chat1'), isNull);
    expect(
      (await repoB.cachedChat('alice.png', 'chat1'))!.messages.single.mes,
      'B 旧快照',
    );
    await pendingA;
    expect(
      (await repoA.cachedChat('alice.png', 'chat1'))!.messages.single.mes,
      'A 新快照',
    );
    expect(
      (await repoB.cachedChat('alice.png', 'chat1'))!.messages.single.mes,
      'B 旧快照',
    );
  });

  test('阅读样式按服务器+账号持久化，切换账号不继承上一账号', () async {
    final dir = await Directory.systemTemp.createTemp('stgo_style_scope_');
    final db = await AppDb.open(path: inMemoryDatabasePath);
    addTearDown(db.close);
    const base = 'https://a.example';
    final store = SessionStore(
      secure: _NoopSecure(),
      supportDirectory: () async => dir,
    );
    ProviderContainer containerFor(String handle) {
      return ProviderContainer.test(
        overrides: [
          appDbProvider.overrideWithValue(db),
          sessionStoreProvider.overrideWithValue(store),
          initialSessionProvider.overrideWithValue(
            StoredSession(
              baseUrl: base,
              handle: handle,
              client: {
                'baseUrl': base,
                'cookies': <String, Object?>{},
                'csrf': 'tok',
              },
            ),
          ),
        ],
      );
    }

    final ca = containerFor('a');
    ca.listen(readerStyleProvider, (_, _) {});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await ca.read(readerStyleProvider.notifier).setFontSize(22);
    expect(ca.read(readerStyleProvider).fontSize, 22);

    final cb = containerFor('b');
    cb.listen(readerStyleProvider, (_, _) {});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(cb.read(readerStyleProvider), const ReaderStyle());
    await cb.read(readerStyleProvider.notifier).setFontSize(16);
    expect(await db.loadKv(readerStyleKvKey(base), account: 'b'), isNotNull);
    // 账号 b 的首选项不覆盖 a。
    final caAgain = containerFor('a');
    caAgain.listen(readerStyleProvider, (_, _) {});
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(caAgain.read(readerStyleProvider).fontSize, 22);
    final cbAgain = containerFor('b');
    cbAgain.listen(readerStyleProvider, (_, _) {});
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(cbAgain.read(readerStyleProvider).fontSize, 16);
  });

  test('登录时安全存储失败：不进入已登录态、不写明文会话', () async {
    final server = _FakeServer();
    await server.start();
    addTearDown(server.stop);
    final dir = await Directory.systemTemp.createTemp('stgo_login_fail_');
    final db = await AppDb.open(path: inMemoryDatabasePath);
    addTearDown(db.close);
    final store = SessionStore(
      secure: _FailingSecure(),
      supportDirectory: () async => dir,
    );
    final container = ProviderContainer.test(
      overrides: [
        appDbProvider.overrideWithValue(db),
        sessionStoreProvider.overrideWithValue(store),
      ],
    );
    container.listen(sessionProvider, (_, _) {});
    await expectLater(
      container
          .read(sessionProvider.notifier)
          .login(baseUrl: server.baseUrl, handle: 'u', password: 'p'),
      throwsA(
        isA<StException>().having(
          (e) => e.code,
          'code',
          'SECURE_STORAGE_UNAVAILABLE',
        ),
      ),
    );
    expect(container.read(sessionProvider).loggedIn, isFalse);
    expect(File(p.join(dir.path, 'session.json')).existsSync(), isFalse);
  });

  group('send 精确回执与人工核对（Issue #2）', () {
    Future<({_FakeServer server, StRepository repo})> setup({
      required String serverVersion,
      required int enqueueStatus,
      required RemoteTarget target,
    }) async {
      final server = _FakeServer();
      await server.start();
      addTearDown(server.stop);
      final db = await AppDb.open(path: inMemoryDatabasePath);
      addTearDown(db.close);
      final client = SillyTavernClient(baseUrl: server.baseUrl);
      addTearDown(client.close);
      await client.login(handle: 'u', password: 'p');
      final repo = StRepository(client: client, db: db, account: 'u');
      server.enqueueHttpStatus = enqueueStatus;
      return (server: server, repo: repo);
    }

    test('未确认发送被列表截断：按原 ID 精确查到终态，不重发', () async {
      final env = await setup(
        serverVersion: '0.1.23',
        enqueueStatus: 503,
        target: _target,
      );
      final pending = await env.repo.sendPending(
        target: _target,
        text: '结果在截断列表外',
        epoch: 'ep-1',
        serverVersion: '0.1.23',
      );
      expect(pending.state, PendingRequestState.unconfirmed);
      env.server.recoveryJob = RemoteJob(
        id: pending.requestId,
        action: RemoteActions.send,
        state: RemoteJobStates.done,
        created: 1,
        updated: 9,
      ).toJson();

      final resolved = await env.repo.resolvePending(
        pending,
        _observe(serverVersion: '0.1.23'),
      );
      expect(env.server.recoveryCalls, 1, reason: '列表未命中时必须只读精确查询');
      expect(resolved.state, PendingRequestState.sent);
      expect(resolved.job?.state, RemoteJobStates.done);
      expect(env.server.enqueueCalls, 1, reason: '绝不能自动重发');
      expect(StRepository.blocksNewRequest(resolved), isFalse);
    });

    test('已接单但列表截断：精确查询确认 done 后释放旧 claimed', () async {
      final env = await setup(
        serverVersion: '0.1.23',
        enqueueStatus: 0,
        target: _target,
      );
      final pending = await env.repo.sendPending(
        target: _target,
        text: '已完成但被截断',
        epoch: 'ep-1',
        serverVersion: '0.1.23',
      );
      expect(pending.state, PendingRequestState.sent);
      env.server.recoveryJob = RemoteJob(
        id: pending.requestId,
        action: RemoteActions.send,
        state: RemoteJobStates.textDone,
        created: 1,
        updated: 10,
      ).toJson();

      final resolved = await env.repo.resolvePending(
        pending,
        _observe(serverVersion: '0.1.23'),
      );
      expect(env.server.recoveryCalls, 1);
      expect(resolved.state, PendingRequestState.sent);
      expect(resolved.job?.state, RemoteJobStates.textDone);
      expect(resolved.job?.state, isNot(RemoteJobStates.unknown));
      expect(StRepository.blocksNewRequest(resolved), isFalse);
      expect(env.server.enqueueCalls, 1);
    });

    test('旧插件 409 拒绝精确核对：转待人工核对，仍阻塞新发送', () async {
      final env = await setup(
        serverVersion: '0.1.22',
        enqueueStatus: 503,
        target: _target,
      );
      final pending = await env.repo.sendPending(
        target: _target,
        text: '旧插件无法核对',
        epoch: 'ep-1',
        serverVersion: '0.1.22',
      );
      env.server.recoveryHttpStatus = 409;
      env.server.recoveryErrorCode = 'REQUEST_CONFLICT';
      final resolved = await env.repo.resolvePending(
        pending,
        _observe(serverVersion: '0.1.22'),
      );
      expect(env.server.recoveryCalls, 1);
      expect(resolved.state, PendingRequestState.unknown);
      expect(resolved.state, isNot(PendingRequestState.failed));
      expect(resolved.error, 'RECOVERY_UNSUPPORTED');
      expect(StRepository.blocksNewRequest(resolved), isTrue);
      await expectLater(
        env.repo.sendPending(
          target: _target,
          text: '不能盲目重发',
          epoch: 'ep-1',
          serverVersion: '0.1.22',
        ),
        throwsA(
          isA<StException>().having(
            (e) => e.code,
            'code',
            'PENDING_UNRESOLVED',
          ),
        ),
      );
      expect(env.server.enqueueCalls, 1);
    });

    test('精确查询 null：待人工核对但不像失败那样放行新请求', () async {
      final env = await setup(
        serverVersion: '0.1.23',
        enqueueStatus: 503,
        target: _target,
      );
      final pending = await env.repo.sendPending(
        target: _target,
        text: '查无回执',
        epoch: 'ep-1',
        serverVersion: '0.1.23',
      );
      final resolved = await env.repo.resolvePending(
        pending,
        _observe(serverVersion: '0.1.23'),
      );
      expect(env.server.recoveryCalls, 1);
      expect(resolved.state, PendingRequestState.unknown);
      expect(resolved.error, 'QUEUE_EXPIRED');
      expect(StRepository.blocksNewRequest(resolved), isTrue);
    });

    test('人工解除占用后放行新发送，旧核对迟到也不复活', () async {
      final env = await setup(
        serverVersion: '0.1.22',
        enqueueStatus: 503,
        target: _target,
      );
      final pending = await env.repo.sendPending(
        target: _target,
        text: '等人工核对',
        epoch: 'ep-1',
        serverVersion: '0.1.22',
      );
      env.server.recoveryHttpStatus = 409;
      env.server.recoveryErrorCode = 'REQUEST_CONFLICT';
      final observe = _observe(serverVersion: '0.1.22');
      final unknown = await env.repo.resolvePending(pending, observe);
      expect(unknown.state, PendingRequestState.unknown);
      expect(StRepository.needsLiveReconcile(unknown), isFalse);

      final acknowledged = await env.repo.acknowledgePending(unknown);
      expect(acknowledged.state, PendingRequestState.acknowledged);
      expect(acknowledged.error, 'RECOVERY_UNSUPPORTED');
      expect(StRepository.blocksNewRequest(acknowledged), isFalse);
      final stored = await env.repo.db.loadPending(
        env.repo.baseUrl,
        'u',
        pending.requestId,
      );
      expect(stored?.state, PendingRequestState.acknowledged);

      // 旧请求还在界面上的迟到核对不能把已解除占用改回 unknown。
      final late = await env.repo.resolvePending(unknown, observe);
      expect(late.state, PendingRequestState.acknowledged);
      expect(env.server.recoveryCalls, 1, reason: '迟到调用不得再打网络');

      env.server.enqueueHttpStatus = 0;
      final next = await env.repo.sendPending(
        target: _target,
        text: '人工确认后发下一条',
        epoch: 'ep-1',
        serverVersion: '0.1.22',
      );
      expect(next.state, PendingRequestState.sent);
      expect(env.server.enqueueCalls, 2);
      expect(env.server.recoveryCalls, 1);
    });

    test('迟到的解除占用不覆盖已经核对到的终态', () async {
      final env = await setup(
        serverVersion: '0.1.23',
        enqueueStatus: 503,
        target: _target,
      );
      final pending = await env.repo.sendPending(
        target: _target,
        text: '其实已经完成',
        epoch: 'ep-1',
        serverVersion: '0.1.23',
      );
      env.server.recoveryJob = RemoteJob(
        id: pending.requestId,
        action: RemoteActions.send,
        state: RemoteJobStates.done,
        created: 1,
        updated: 9,
      ).toJson();
      final done = await env.repo.resolvePending(
        pending,
        _observe(serverVersion: '0.1.23'),
      );
      expect(done.state, PendingRequestState.sent);
      expect(done.job?.state, RemoteJobStates.done);

      final staleAck = await env.repo.acknowledgePending(pending);
      expect(staleAck.state, PendingRequestState.sent);
      expect(staleAck.job?.state, RemoteJobStates.done);
      final stored = await env.repo.db.loadPending(
        env.repo.baseUrl,
        'u',
        pending.requestId,
      );
      expect(stored?.state, PendingRequestState.sent);
      expect(stored?.job?.state, RemoteJobStates.done);
    });
  });
}
