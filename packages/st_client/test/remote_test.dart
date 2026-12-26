import 'dart:convert';
import 'dart:io';

import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:test/test.dart';

/// 遥控插件接口契约测试（st-remote-poc 0.1.22，设计稿 §12.3）。
void main() {
  late HttpServer server;
  late String baseUrl;
  late List<Map<String, Object?>> pluginCalls;
  var enqueueError = '';
  var enqueueStatus = 409;
  var recoveryBody = <String, Object?>{'job': null};

  Future<void> respond(
    HttpResponse res,
    Object? body, {
    int status = 200,
    List<String> setCookie = const [],
    ContentType? type,
  }) async {
    res.statusCode = status;
    res.headers.contentType = type ?? ContentType.json;
    if (setCookie.isNotEmpty) res.headers.set('set-cookie', setCookie);
    if (body is String) {
      res.write(body);
    } else {
      res.write(jsonEncode(body));
    }
    await res.close();
  }

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://127.0.0.1:${server.port}';
    pluginCalls = [];
    server.listen((req) async {
      final raw = await utf8.decoder.bind(req).join();
      final path = req.uri.path;
      if (req.method == 'GET' && path == '/csrf-token') {
        await respond(req.response, {'token': 'tok-1'});
        return;
      }
      if (path == '/api/users/login') {
        await respond(
          req.response,
          {'handle': 'u'},
          setCookie: ['session=s1; Path=/; HttpOnly'],
        );
        return;
      }
      if (path.startsWith('/api/plugins/st-remote-poc/')) {
        pluginCalls.add({
          'path': path,
          'csrf': req.headers.value('x-csrf-token'),
          'cookie': req.headers.value('cookie'),
          'body': jsonDecode(raw),
        });
        if (path.endsWith('/observe')) {
          await respond(req.response, {
            'epoch': 'e-1',
            'serverVersion': '0.1.22',
            'recoveryProtocol': 2,
            'tagProtocol': 2,
            'tagStatus': 'ready',
            'online': true,
            'workerPresence': 'fresh',
            'ready': true,
            'canSwitch': true,
            'workerBlocker': '',
            'chatVersion': 'v1:10:20:30',
            'draftScope': 'd1',
            'readerScope': 'r1',
            'jobs': [],
          });
          return;
        }
        if (path.endsWith('/enqueue')) {
          if (enqueueError.isNotEmpty) {
            await respond(req.response, {
              'error': enqueueError,
            }, status: enqueueStatus);
            return;
          }
          final body = jsonDecode(raw) as Map<String, Object?>;
          await respond(req.response, {
            'id': body['requestId'],
            'action': body['action'],
            'state': 'queued',
            'created': 100,
            'updated': 100,
            'reason': '',
            'steps': [
              {'state': 'queued', 'time': 100, 'reason': ''},
            ],
          });
          return;
        }
        if (path.endsWith('/recovery-status')) {
          await respond(
            req.response,
            recoveryBody,
            status: recoveryBody.containsKey('error') ? 409 : 200,
          );
          return;
        }
        await respond(req.response, {'error': 'UNSUPPORTED_CHAT'}, status: 400);
        return;
      }
      await respond(
        req.response,
        'not found',
        status: 404,
        type: ContentType.text,
      );
    });
  });

  tearDown(() {
    pluginCalls.clear();
    enqueueError = '';
    enqueueStatus = 409;
    recoveryBody = {'job': null};
  });

  test('observe 带 csrf 与 cookie，解析状态', () async {
    final client = SillyTavernClient(baseUrl: baseUrl);
    await client.login(handle: 'u', password: 'p');
    final o = await client.remoteObserve(
      const RemoteTarget(avatar: 'Alice.png', chat: 'Alice - 2026'),
    );
    expect(o.epoch, 'e-1');
    expect(o.ready, isTrue);
    expect(o.jobs, isEmpty);
    expect(pluginCalls, hasLength(1));
    expect(pluginCalls.single['path'], '/api/plugins/st-remote-poc/observe');
    expect(pluginCalls.single['csrf'], 'tok-1');
    expect(
      (pluginCalls.single['cookie'] as String).contains('session=s1'),
      isTrue,
    );
    expect(pluginCalls.single['body'], {
      'target': {'avatar': 'Alice.png', 'chat': 'Alice - 2026'},
    });
    client.close();
  });

  test('enqueue send 带文本与 ref 才带对应字段', () async {
    final client = SillyTavernClient(baseUrl: baseUrl);
    await client.login(handle: 'u', password: 'p');
    const target = RemoteTarget(avatar: 'Alice.png', chat: 'c');
    final job = await client.remoteEnqueue(
      target: target,
      epoch: 'e-1',
      requestId: 'a' * 32,
      action: RemoteActions.send,
      text: '你好',
    );
    expect(job.id, 'a' * 32);
    expect(job.action, 'send');
    expect(job.state, 'queued');
    final body = pluginCalls.single['body'] as Map<String, Object?>;
    expect(body['text'], '你好');
    expect(body.containsKey('ref'), isFalse);
    expect(body.containsKey('destination'), isFalse);
    expect(body['requestId'], 'a' * 32);

    const ref = FloorRef(
      index: 2,
      sendDate: 'Thu, 25 Dec 2025 09:00:00 GMT',
      swipeId: 0,
      isUser: false,
      contentVersion: '0123456789abcd',
    );
    await client.remoteEnqueue(
      target: target,
      epoch: 'e-1',
      requestId: 'b' * 32,
      action: RemoteActions.delete,
      ref: ref,
    );
    final body2 = pluginCalls.last['body'] as Map<String, Object?>;
    expect(body2.containsKey('text'), isFalse);
    expect((body2['ref'] as Map)['contentVersion'], '0123456789abcd');
    expect(body2['action'], 'delete');
    client.close();
  });

  test('插件错误码映射为协议错误（原样保留 code）', () async {
    final client = SillyTavernClient(baseUrl: baseUrl);
    await client.login(handle: 'u', password: 'p');
    enqueueError = 'WORKER_OFFLINE';
    await expectLater(
      client.remoteEnqueue(
        target: const RemoteTarget(avatar: 'Alice.png', chat: 'c'),
        epoch: 'e-1',
        requestId: 'c' * 32,
        action: RemoteActions.send,
        text: 'hi',
      ),
      throwsA(
        isA<StException>()
            .having((e) => e.channel, 'channel', StChannel.protocol)
            .having((e) => e.code, 'code', 'WORKER_OFFLINE')
            .having((e) => e.statusCode, 'status', 409)
            .having((e) => e.userMessage, 'message', '电脑页面没接单，先把酒馆页面打开'),
      ),
    );
    enqueueError = 'QUEUE_RESET';
    await expectLater(
      client.remoteEnqueue(
        target: const RemoteTarget(avatar: 'Alice.png', chat: 'c'),
        epoch: 'old',
        requestId: 'd' * 32,
        action: RemoteActions.send,
        text: 'hi',
      ),
      throwsA(
        isA<StException>()
            .having((e) => e.code, 'code', 'QUEUE_RESET')
            .having((e) => e.userMessage, 'message', '电脑端队列已重置，请重新观察后再操作'),
      ),
    );
    client.close();
  });

  test('插件 5xx/408 的 JSON 错误体映射为网络 HTTP，不当作明确协议拒绝', () async {
    final client = SillyTavernClient(baseUrl: baseUrl);
    await client.login(handle: 'u', password: 'p');
    enqueueError = 'INTERNAL_ERROR';
    for (final status in [500, 502, 503, 504, 408]) {
      enqueueStatus = status;
      await expectLater(
        client.remoteEnqueue(
          target: const RemoteTarget(avatar: 'Alice.png', chat: 'c'),
          epoch: 'e-1',
          requestId: 'e' * 32,
          action: RemoteActions.send,
          text: 'hi',
        ),
        throwsA(
          isA<StException>()
              .having((e) => e.channel, 'channel', StChannel.network)
              .having((e) => e.code, 'code', 'HTTP')
              .having((e) => e.statusCode, 'status', status),
        ),
        reason: 'HTTP $status 的 JSON 错误体可能发生在服务端已入队或执行之后，不能表现为插件明确拒绝',
      );
    }
    enqueueStatus = 400;
    enqueueError = 'INVALID_MESSAGE';
    await expectLater(
      client.remoteEnqueue(
        target: const RemoteTarget(avatar: 'Alice.png', chat: 'c'),
        epoch: 'e-1',
        requestId: 'f' * 32,
        action: RemoteActions.send,
        text: 'hi',
      ),
      throwsA(
        isA<StException>()
            .having((e) => e.channel, 'channel', StChannel.protocol)
            .having((e) => e.code, 'code', 'INVALID_MESSAGE')
            .having((e) => e.statusCode, 'status', 400),
      ),
    );
    client.close();
  });

  test('recovery-status：无任务返回 null，有任务返回 job', () async {
    final client = SillyTavernClient(baseUrl: baseUrl);
    await client.login(handle: 'u', password: 'p');
    const target = RemoteTarget(avatar: 'Alice.png', chat: 'c');
    final none = await client.remoteRecoveryStatus(
      target: target,
      epoch: 'e-1',
      requestId: 'e' * 32,
    );
    expect(none, isNull);
    expect(
      pluginCalls.last['path'],
      '/api/plugins/st-remote-poc/recovery-status',
    );
    expect(pluginCalls.last['body'], {
      'target': {'avatar': 'Alice.png', 'chat': 'c'},
      'epoch': 'e-1',
      'requestId': 'e' * 32,
    });

    recoveryBody = {
      'job': {
        'id': 'e' * 32,
        'action': 'roll',
        'state': 'done',
        'created': 100,
        'updated': 200,
        'reason': '',
        'steps': [
          {'state': 'queued', 'time': 100, 'reason': ''},
          {'state': 'done', 'time': 200, 'reason': ''},
        ],
      },
    };
    final job = await client.remoteRecoveryStatus(
      target: target,
      epoch: 'e-1',
      requestId: 'e' * 32,
    );
    expect(job?.state, 'done');
    expect(job?.action, 'roll');
    expect(job?.steps, hasLength(2));
    client.close();
  });

  test('409 REQUEST_CONFLICT 与 401 非 JSON 也映射对', () async {
    final client = SillyTavernClient(baseUrl: baseUrl);
    await client.login(handle: 'u', password: 'p');
    recoveryBody = {'error': 'REQUEST_CONFLICT'};
    final server2 = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server2.close);
    server2.listen((req) async {
      await utf8.decoder.bind(req).join();
      if (req.uri.path == '/csrf-token') {
        await respond(req.response, {'token': 't'});
        return;
      }
      await respond(
        req.response,
        'login required',
        status: 401,
        type: ContentType.text,
      );
    });
    final c2 = SillyTavernClient(baseUrl: 'http://127.0.0.1:${server2.port}');
    await expectLater(
      c2.remoteObserve(const RemoteTarget(avatar: 'a', chat: 'c')),
      throwsA(
        isA<StException>()
            .having((e) => e.code, 'code', 'LOGIN_REQUIRED')
            .having((e) => e.statusCode, 'status', 401),
      ),
    );
    await expectLater(
      client.remoteRecoveryStatus(
        target: const RemoteTarget(avatar: 'a', chat: 'c'),
        epoch: 'e-1',
        requestId: 'f' * 32,
      ),
      throwsA(
        isA<StException>()
            .having((e) => e.code, 'code', 'REQUEST_CONFLICT')
            .having((e) => e.statusCode, 'status', 409),
      ),
    );
    c2.close();
    client.close();
  });
}
