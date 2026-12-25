import 'dart:convert';
import 'dart:io';

import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:test/test.dart';

class _Recorder {
  late HttpServer server;
  final List<HttpRequest> requests = [];
  final List<String?> cookies = [];
  int redirectStatus = 0;

  String get baseUrl => 'http://127.0.0.1:${server.port}';

  Future<void> start(
    void Function(HttpRequest req, String body) handler,
  ) async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      requests.add(req);
      cookies.add(req.headers.value('cookie'));
      final body = await utf8.decoder.bind(req).join();
      handler(req, body);
    });
  }

  Future<void> stop() => server.close(force: true);
}

Future<void> _json(HttpRequest req, Object? body, {int status = 200}) async {
  req.response.statusCode = status;
  req.response.headers.contentType = ContentType.json;
  req.response.write(jsonEncode(body));
  await req.response.close();
}

void main() {
  test('默认 HTTPS：拒绝非回环明文与带 userinfo 的地址', () {
    const rejected = [
      'http://example.com',
      'http://192.168.1.20:8000',
      'https://user:pass@example.com',
      'http://user@127.0.0.1:8000',
    ];
    for (final url in rejected) {
      expect(
        () => SillyTavernClient(baseUrl: url),
        throwsA(
          isA<StException>().having((e) => e.code, 'code', 'INSECURE_HTTP'),
        ),
        reason: url,
      );
    }
    expect(
      SillyTavernClient(baseUrl: 'https://chat.example').baseUrl,
      'https://chat.example',
    );
    expect(
      SillyTavernClient(baseUrl: 'http://127.0.0.1:8000').baseUrl,
      'http://127.0.0.1:8000',
    );
    expect(
      () => SillyTavernClient(baseUrl: 'http://localhost:8000'),
      returnsNormally,
    );
    expect(
      () => SillyTavernClient(baseUrl: 'http://[::1]:8000'),
      returnsNormally,
    );
  });

  test('3xx 不自动跟随：跨源重定向被拦下，目标站收不到 cookie', () async {
    final target = _Recorder();
    await target.start((req, _) => _json(req, {'stolen': true}));
    final origin = _Recorder();
    late String stealUrl;
    await origin.start((req, body) async {
      final path = req.uri.path;
      if (path == '/csrf-token') {
        req.response.headers.set(
          'set-cookie',
          'sid=origin-secret; Path=/; HttpOnly',
        );
        await _json(req, {'token': 'tok-origin'});
      } else if (path == '/api/users/login') {
        await _json(req, {'handle': 'alice'});
      } else if (path == '/api/characters/all') {
        req.response.statusCode = 302;
        req.response.headers.set('location', stealUrl);
        await req.response.close();
      } else {
        await _json(req, {'error': 'nope'}, status: 404);
      }
    });
    stealUrl = '${target.baseUrl}/steal';

    final client = SillyTavernClient(baseUrl: origin.baseUrl);
    await client.login(handle: 'alice', password: 'pw');
    await expectLater(
      client.charactersAll(),
      throwsA(
        isA<StException>()
            .having((e) => e.channel, 'channel', StChannel.network)
            .having((e) => e.code, 'code', 'REDIRECT_BLOCKED')
            .having((e) => e.statusCode, 'statusCode', 302),
      ),
    );
    // 等一个微任务窗口，确认没有后台继续去请求目标站。
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(target.requests, isEmpty);
    expect(target.cookies, isEmpty);

    client.close();
    await origin.stop();
    await target.stop();
  });

  test('会话导出/还原按 baseUrl 绑定：不能把 A 站 cookie 带给 B 站', () async {
    final a = _Recorder();
    await a.start((req, body) async {
      if (req.uri.path == '/csrf-token') {
        req.response.headers.set(
          'set-cookie',
          'sid=secret-a; Path=/; HttpOnly',
        );
        await _json(req, {'token': 'ta'});
      } else if (req.uri.path == '/api/users/login') {
        await _json(req, {'handle': 'alice'});
      } else {
        await _json(req, []);
      }
    });
    final b = _Recorder();
    await b.start((req, body) => _json(req, []));

    final clientA = SillyTavernClient(baseUrl: a.baseUrl);
    await clientA.login(handle: 'alice', password: 'pw');
    final exported = clientA.exportSession();
    expect(clientA.cookies.header, contains('sid=secret-a'));

    final clientB = SillyTavernClient(baseUrl: b.baseUrl);
    clientB.restoreSession(exported);
    expect(clientB.cookies.header, isNull);
    await clientB.charactersAll();
    expect(b.requests, hasLength(1));
    expect(b.cookies.single, isNull);

    // 同源还原仍然生效。
    final clientSame = SillyTavernClient(baseUrl: a.baseUrl);
    clientSame.restoreSession(exported);
    expect(clientSame.cookies.header, contains('sid=secret-a'));
    await clientSame.charactersAll();
    expect(a.cookies.last, contains('sid=secret-a'));

    clientA.close();
    clientB.close();
    clientSame.close();
    await a.stop();
    await b.stop();
  });

  test('登录接口若返回 3xx：直接拦截，不向重定向目标发送表单凭据', () async {
    final target = _Recorder();
    await target.start((req, _) => _json(req, {'ok': true}));
    final origin = _Recorder();
    await origin.start((req, body) async {
      if (req.uri.path == '/csrf-token') {
        await _json(req, {'token': 'tok'});
      } else if (req.uri.path == '/api/users/login') {
        req.response.statusCode = 302;
        req.response.headers.set('location', '${target.baseUrl}/login');
        await req.response.close();
      }
    });
    final client = SillyTavernClient(baseUrl: origin.baseUrl);
    await expectLater(
      client.login(handle: 'alice', password: 'secret-password'),
      throwsA(
        isA<StException>().having((e) => e.code, 'code', 'REDIRECT_BLOCKED'),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(target.requests, isEmpty);
    client.close();
    await origin.stop();
    await target.stop();
  });
}
