import 'dart:convert';
import 'dart:io';

import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:test/test.dart';

class _Req {
  _Req(this.method, this.uri, this.headers, this.body);

  final String method;
  final Uri uri;
  final HttpHeaders headers;
  final String body;

  String? get authorization => headers.value('authorization');
}

Map<String, Object?> _job(
  String id, {
  String state = 'queued',
  String reason = '',
  int created = 1700000000000,
  int updated = 1700000000001,
  Object? result,
}) => {
  'protocolVersion': 1,
  'id': id,
  'executionRoute': 'cloud',
  'action': 'send',
  'target': {'avatar': 'Alice.png', 'chat': 'Alice - fixture'},
  'payload': {'text': 'server echo must not enter client model'},
  'fingerprint': '{"fixture":true}',
  'state': state,
  'created': created,
  'updated': updated,
  'reason': reason,
  'steps': [
    {'state': 'queued', 'time': created, 'reason': ''},
  ],
  'result': result,
};

void main() {
  const token = 'runner-token-0123456789abcdef';
  const requestId = '0123456789abcdef0123456789abcdef';
  final target = const RemoteTarget(
    avatar: 'Alice.png',
    chat: 'Alice - fixture',
  );

  late HttpServer server;
  late String baseUrl;
  late List<_Req> log;
  late Future<void> Function(HttpRequest request) handler;

  Future<void> reply(
    HttpResponse response, {
    int status = 200,
    Object? body,
    String raw = '',
    Map<String, String> headers = const {},
  }) async {
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    headers.forEach(response.headers.set);
    response.write(body == null ? raw : jsonEncode(body));
    await response.close();
  }

  setUp(() async {
    log = [];
    handler = (request) async {
      await reply(
        request.response,
        status: 404,
        body: {
          'error': {'code': 'not_found'},
        },
      );
    };
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final body = await utf8.decoder.bind(request).join();
      log.add(_Req(request.method, request.uri, request.headers, body));
      await handler(request);
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  CloudRunnerClient client() =>
      CloudRunnerClient(baseUrl: '$baseUrl/', token: token);

  group('constructor/security boundary', () {
    test('接受 HTTPS 与回环 HTTP，拒绝非回环明文', () {
      final https = CloudRunnerClient(
        baseUrl: 'https://runner.example/',
        token: token,
      );
      expect(https.baseUrl, 'https://runner.example');
      https.close();

      expect(
        CloudRunnerClient(
          baseUrl: 'http://localhost:18400/',
          token: token,
        ).baseUrl,
        'http://localhost:18400',
      );
      expect(
        CloudRunnerClient.normalizeBaseUrl('runner.example'),
        'https://runner.example',
      );
      expect(() => client().close(), returnsNormally);
      expect(
        () => CloudRunnerClient(baseUrl: 'http://runner.example', token: token),
        throwsA(
          isA<StException>().having((e) => e.code, 'code', 'INSECURE_HTTP'),
        ),
      );
      expect(
        () => CloudRunnerClient(
          baseUrl: 'https://user:pass@runner.example',
          token: token,
        ),
        throwsA(
          isA<StException>().having((e) => e.code, 'code', 'INVALID_MESSAGE'),
        ),
      );
    });

    test('令牌过短或含空白直接拒绝，不发起请求', () {
      for (final bad in ['short', 'valid-token-with space-1234']) {
        expect(
          () => CloudRunnerClient(baseUrl: baseUrl, token: bad),
          throwsA(
            isA<StException>().having(
              (e) => e.code,
              'code',
              'RUNNER_UNAUTHORIZED',
            ),
          ),
        );
      }
      expect(log, isEmpty);
    });

    test('缺少 scheme 时默认 HTTPS，去掉尾斜杠且拒绝 query 与非根路径', () {
      expect(
        CloudRunnerClient.normalizeBaseUrl(' cloud.example/ '),
        'https://cloud.example',
      );
      for (final bad in [
        'https://',
        'https://cloud.example/api',
        'http://127.0.0.1:1/x',
      ]) {
        expect(
          () => CloudRunnerClient(baseUrl: bad, token: token),
          throwsA(
            isA<StException>().having((e) => e.code, 'code', 'INVALID_MESSAGE'),
          ),
        );
      }
      expect(
        () => CloudRunnerClient(
          baseUrl: 'https://cloud.example/api?token=x',
          token: token,
        ),
        throwsA(
          isA<StException>().having((e) => e.code, 'code', 'INVALID_MESSAGE'),
        ),
      );
    });
  });

  test('health 只读探测不带 Bearer，要求 {ok:true}', () async {
    handler = (request) async {
      await reply(request.response, body: {'ok': true});
    };
    expect(await client().health(), isTrue);
    expect(log.single.method, 'GET');
    expect(log.single.uri.path, '/healthz');
    expect(log.single.authorization, isNull);

    handler = (request) async {
      await reply(request.response, body: {'ok': 'yes'});
    };
    await expectLater(
      client().health(),
      throwsA(isA<StException>().having((e) => e.code, 'code', 'BAD_RESPONSE')),
    );

    handler = (request) async {
      await reply(
        request.response,
        status: 404,
        body: {
          'error': {'code': 'not_found'},
        },
      );
    };
    await expectLater(
      client().health(),
      throwsA(
        isA<StException>()
            .having((e) => e.code, 'code', 'HTTP')
            .having((e) => e.channel, 'channel', StChannel.network)
            .having((e) => e.statusCode, 'status', 404),
      ),
    );
  });

  test('enqueueSend 发送精确协议体与 Bearer，解析安全投影', () async {
    handler = (request) async {
      expect(request.method, 'POST');
      await reply(
        request.response,
        status: 202,
        body: {'job': _job(requestId)},
      );
    };
    final job = await client().enqueueSend(
      requestId: requestId,
      target: target,
      text: 'hello cloud',
    );
    expect(job.id, requestId);
    expect(job.state, 'queued');
    expect(job.isTerminal, isFalse);
    expect(log.single.method, 'POST');
    expect(log.single.uri.path, '/v1/jobs');
    expect(log.single.authorization, 'Bearer $token');
    expect(
      log.single.headers.value('content-type'),
      contains('application/json'),
    );
    expect(jsonDecode(log.single.body), {
      'requestId': requestId,
      'executionRoute': 'cloud',
      'action': 'send',
      'target': {'avatar': 'Alice.png', 'chat': 'Alice - fixture'},
      'payload': {'text': 'hello cloud'},
    });
    expect(job.toString(), isNot(contains('server echo')));
  });

  test('幂等重放 200 返回原任务，getJob 解析终态结果', () async {
    handler = (request) async {
      if (request.method == 'POST') {
        await reply(
          request.response,
          status: 200,
          body: {'job': _job(requestId)},
        );
        return;
      }
      await reply(
        request.response,
        body: {
          'job': _job(
            requestId,
            state: 'done',
            updated: 1700000000002,
            result: {'chatCount': 3, 'assistantIndex': 2},
          ),
        },
      );
    };
    final c = client();
    final queued = await c.enqueueSend(
      requestId: requestId,
      target: target,
      text: 'hello cloud',
    );
    expect(queued.state, 'queued');
    final done = await c.getJob(requestId);
    expect(done.isTerminal, isTrue);
    expect(done.result!.chatCount, 3);
    expect(done.result!.assistantIndex, 2);
    expect(log.last.uri.path, '/v1/jobs/$requestId');
    expect(log.last.authorization, 'Bearer $token');
  });

  test('listJobs 限制 1..100，结果不超 limit 且校验 id 一致', () async {
    handler = (request) async {
      await reply(
        request.response,
        body: {
          'jobs': [_job(requestId), _job('f' * 32)],
        },
      );
    };
    final jobs = await client().listJobs(limit: 2);
    expect(jobs.map((j) => j.id), [requestId, 'f' * 32]);
    expect(log.single.uri.queryParameters['limit'], '2');
    expect(log.single.authorization, 'Bearer $token');
    await expectLater(
      client().listJobs(limit: 0),
      throwsA(
        isA<StException>().having((e) => e.code, 'code', 'INVALID_MESSAGE'),
      ),
    );
    expect(log, hasLength(1));
  });

  test('本地拒绝非法 requestId/target/text，不向网关发请求', () async {
    final c = client();
    final cases = <Future<Object?> Function()>[
      () => c.enqueueSend(requestId: 'A' * 32, target: target, text: 'hello'),
      () => c.enqueueSend(
        requestId: requestId,
        target: const RemoteTarget(avatar: '../Alice.png', chat: 'c'),
        text: 'hello',
      ),
      () => c.enqueueSend(
        requestId: requestId,
        target: const RemoteTarget(avatar: 'Alice.png', chat: '../c'),
        text: 'hello',
      ),
      () => c.enqueueSend(requestId: requestId, target: target, text: '/help'),
      () =>
          c.enqueueSend(requestId: requestId, target: target, text: 'a\u0000b'),
      () => c.getJob('not-hex'),
    ];
    for (final run in cases) {
      await expectLater(
        run(),
        throwsA(
          isA<StException>().having((e) => e.code, 'code', 'INVALID_MESSAGE'),
        ),
      );
    }
    expect(log, isEmpty);
  });

  test('401/409/400/404/500 映射稳定，错误 detail 不泄漏 token', () async {
    final statuses = <int, (String, StChannel)>{
      401: ('RUNNER_UNAUTHORIZED', StChannel.protocol),
      409: ('REQUEST_CONFLICT', StChannel.protocol),
      400: ('INVALID_MESSAGE', StChannel.protocol),
      404: ('RUNNER_JOB_NOT_FOUND', StChannel.protocol),
      500: ('HTTP', StChannel.network),
    };
    for (final entry in statuses.entries) {
      handler = (request) async {
        await reply(
          request.response,
          status: entry.key,
          body: {
            'error': {'code': entry.key == 401 ? 'unauthorized' : 'fixture'},
          },
        );
      };
      await expectLater(
        client().getJob(requestId),
        throwsA(
          isA<StException>()
              .having((e) => e.statusCode, 'status', entry.key)
              .having((e) => e.channel, 'channel', entry.value.$2)
              .having((e) => e.code, 'code', entry.value.$1)
              .having((e) => e.detail, 'detail', isNot(contains(token))),
        ),
      );
    }
  });

  test('3xx 一律不跟随重定向，不把 Bearer 带给其他地址', () async {
    var otherHits = 0;
    final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => other.close(force: true));
    other.listen((request) async {
      otherHits++;
      await reply(request.response, body: {'job': _job(requestId)});
    });
    handler = (request) async {
      await reply(
        request.response,
        status: 302,
        body: {'redirect': true},
        headers: {'location': 'http://127.0.0.1:${other.port}/v1/jobs'},
      );
    };
    await expectLater(
      client().enqueueSend(requestId: requestId, target: target, text: 'hello'),
      throwsA(
        isA<StException>().having((e) => e.code, 'code', 'REDIRECT_BLOCKED'),
      ),
    );
    expect(otherHits, 0);
    expect(log, hasLength(1));
  });

  test('响应格式/状态/结果畸形均报 BAD_RESPONSE', () async {
    final badBodies = <String>[
      'not json',
      jsonEncode({'job': _job(requestId, state: 'replied')}),
      jsonEncode({'job': _job(requestId, state: 'done')}),
      jsonEncode({
        'job': _job(
          requestId,
          state: 'done',
          result: {'chatCount': 2, 'assistantIndex': 2},
        ),
      }),
      jsonEncode({
        'job': {..._job(requestId), 'id': 'f' * 32},
      }),
    ];
    for (final raw in badBodies) {
      handler = (request) async {
        await reply(request.response, body: null, raw: raw);
      };
      await expectLater(
        client().getJob(requestId),
        throwsA(
          isA<StException>().having((e) => e.code, 'code', 'BAD_RESPONSE'),
        ),
      );
    }
  });

  test('2xx 响应超过 1 MiB 或非 UTF-8 报 BAD_RESPONSE，不泄漏为 HTTP', () async {
    handler = (request) async {
      await reply(request.response, body: null, raw: 'x' * (1024 * 1024 + 1));
    };
    await expectLater(
      client().getJob(requestId),
      throwsA(
        isA<StException>()
            .having((e) => e.code, 'code', 'BAD_RESPONSE')
            .having((e) => e.channel, 'channel', StChannel.protocol),
      ),
    );

    handler = (request) async {
      request.response.statusCode = 200;
      request.response.headers.contentType = ContentType.json;
      request.response.add([0xff, 0xfe, 0xfd]);
      await request.response.close();
    };
    await expectLater(
      client().getJob(requestId),
      throwsA(
        isA<StException>()
            .having((e) => e.code, 'code', 'BAD_RESPONSE')
            .having((e) => e.channel, 'channel', StChannel.protocol),
      ),
    );
  });
}
