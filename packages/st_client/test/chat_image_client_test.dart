import 'dart:io';
import 'dart:typed_data';

import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:test/test.dart';

import '_image.dart' as fixture;

class _Logged {
  _Logged(this.path, this.cookie, this.accept);
  final String path;
  final String? cookie;
  final String? accept;
}

void main() {
  late HttpServer server;
  late String baseUrl;
  late HttpServer other;
  late String otherUrl;
  late List<_Logged> log;
  var otherHits = 0;

  setUp(() async {
    log = [];
    otherHits = 0;
    other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    otherUrl = 'http://127.0.0.1:${other.port}';
    other.listen((req) async {
      otherHits++;
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType('image', 'png');
      req.response.add(fixture.pngBytes);
      await req.response.close();
    });
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://127.0.0.1:${server.port}';
    server.listen((req) async {
      log.add(
        _Logged(
          req.uri.path,
          req.headers.value('cookie'),
          req.headers.value('accept'),
        ),
      );
      final res = req.response;
      switch (req.uri.path) {
        case '/user/images/cat.png':
          res.statusCode = 200;
          res.headers.contentType = ContentType('image', 'png');
          res.add(fixture.pngBytes);
          await res.close();
        case '/user/files/redirect.png':
          res.statusCode = 302;
          res.headers.set('location', '$otherUrl/user/images/cat.png');
          await res.close();
        case '/user/images/missing.png':
          res.statusCode = 404;
          res.headers.contentType = ContentType.text;
          res.write('not found');
          await res.close();
        case '/user/images/forbidden.png':
          res.statusCode = 403;
          res.headers.contentType = ContentType.text;
          res.write('login required');
          await res.close();
        case '/user/images/html.png':
          res.statusCode = 200;
          res.headers.contentType = ContentType.html;
          res.write('<html>not an image</html>');
          await res.close();
        case '/user/images/spoof.png':
          res.statusCode = 200;
          res.headers.contentType = ContentType('image', 'png');
          res.write('<html>spoofed image/png</html>');
          await res.close();
        case '/user/images/svg.png':
          res.statusCode = 200;
          res.headers.contentType = ContentType('image', 'svg+xml');
          res.write('<svg xmlns="http://www.w3.org/2000/svg"></svg>');
          await res.close();
        case '/user/images/empty.png':
          res.statusCode = 200;
          res.headers.contentType = ContentType('image', 'png');
          await res.close();
        case '/user/images/slow.png':
          res.statusCode = 200;
          res.headers.contentType = ContentType('image', 'png');
          res.add(fixture.pngBytes.sublist(0, 8));
          await res.flush();
          try {
            await Future<void>.delayed(const Duration(milliseconds: 800));
            await res.close();
          } catch (_) {
            // 客户端取消后连接被关闭，写入可能中断。
          }
        case '/user/images/huge.png':
          res.statusCode = 200;
          res.headers.contentType = ContentType('image', 'png');
          try {
            final chunk = Uint8List(64 * 1024)..fillRange(0, 8, 137);
            var written = 0;
            while (written <= SillyTavernClient.maxChatImageBytes) {
              res.add(chunk);
              written += chunk.length;
            }
            await res.close();
          } catch (_) {
            // 客户端在超限时主动取消读取，服务端写入可能中断。
          }
        default:
          res.statusCode = 500;
          await res.close();
      }
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await other.close(force: true);
  });

  SillyTavernClient loggedIn() {
    final client = SillyTavernClient(baseUrl: baseUrl);
    client.restoreSession({
      'baseUrl': baseUrl,
      'cookies': {'session': 'secret-cookie'},
    });
    return client;
  }

  test('同源 GET 带会话 cookie 与图片 Accept，返回位图字节', () async {
    final client = loggedIn();
    final bytes = await client.fetchChatImage('user/images/cat.png');
    expect(bytes, fixture.pngBytes);
    final req = log.single;
    expect(req.path, '/user/images/cat.png');
    expect(req.cookie, contains('session=secret-cookie'));
    expect(req.accept, contains('image/png'));
    client.close();
  });

  test('非法路径/跨源/路径穿越直接拒绝，不发请求', () async {
    final client = loggedIn();
    for (final path in [
      'https://evil.invalid/user/images/cat.png',
      '//evil.invalid/user/images/cat.png',
      '/user/images/../secret.png',
      '/user/images/%2e%2e/secret.png',
      '/user/images/a%2Fb.png',
      '/user/images/a.png?x=1',
      '/user/backgrounds/a.png',
      '/user/images/a.svg',
    ]) {
      await expectLater(
        client.fetchChatImage(path),
        throwsA(
          isA<StException>()
              .having((e) => e.code, 'code', 'IMAGE_PATH_BLOCKED')
              .having((e) => e.userMessage, 'message', contains('同源')),
        ),
        reason: path,
      );
    }
    expect(log, isEmpty);
    client.close();
  });

  test('3xx 不跟随跨源重定向，不泄漏 cookie', () async {
    final client = loggedIn();
    await expectLater(
      client.fetchChatImage('/user/files/redirect.png'),
      throwsA(
        isA<StException>().having((e) => e.code, 'code', 'REDIRECT_BLOCKED'),
      ),
    );
    expect(log, hasLength(1));
    expect(log.single.path, '/user/files/redirect.png');
    expect(log.single.cookie, contains('session=secret-cookie'));
    expect(otherHits, 0);
    client.close();
  });

  test('404 与空 200 返回 null，不视为网络错误', () async {
    final client = loggedIn();
    expect(await client.fetchChatImage('/user/images/missing.png'), isNull);
    expect(await client.fetchChatImage('/user/images/empty.png'), isNull);
    client.close();
  });

  test('403 明确失败，用户可见提示重新登录', () async {
    final client = loggedIn();
    await expectLater(
      client.fetchChatImage('/user/images/forbidden.png'),
      throwsA(
        isA<StException>()
            .having((e) => e.code, 'code', 'HTTP')
            .having((e) => e.statusCode, 'status', 403)
            .having((e) => e.userMessage, 'message', contains('重新登录')),
      ),
    );
    client.close();
  });

  test('HTML/SVG/伪造 image MIME 均拒绝', () async {
    final client = loggedIn();
    for (final path in [
      '/user/images/html.png',
      '/user/images/spoof.png',
      '/user/images/svg.png',
    ]) {
      await expectLater(
        client.fetchChatImage(path),
        throwsA(
          isA<StException>().having((e) => e.code, 'code', 'IMAGE_INVALID'),
        ),
        reason: path,
      );
    }
    client.close();
  });

  test('流式读取超过 12 MiB 上限立即失败', () async {
    final client = loggedIn();
    await expectLater(
      client.fetchChatImage('/user/images/huge.png'),
      throwsA(
        isA<StException>().having((e) => e.code, 'code', 'IMAGE_TOO_LARGE'),
      ),
    );
    client.close();
  });

  test('非 200/3xx/404 状态映射为 HTTP 错误', () async {
    final client = loggedIn();
    await expectLater(
      client.fetchChatImage('/user/images/unknown.png'),
      throwsA(
        isA<StException>()
            .having((e) => e.code, 'code', 'HTTP')
            .having((e) => e.statusCode, 'status', 500),
      ),
    );
    client.close();
  });

  test('取消在途慢速配图立即以 CANCELED 结束，不落半张图', () async {
    final client = loggedIn();
    final request = ChatImageRequest();
    final future = client.fetchChatImage(
      '/user/images/slow.png',
      request: request,
    );
    for (var i = 0; i < 50 && log.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(log.single.path, '/user/images/slow.png');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    request.cancel();
    await expectLater(
      future,
      throwsA(isA<StException>().having((e) => e.code, 'code', 'CANCELED')),
    );
    expect(request.isCancelled, isTrue);
    await expectLater(
      client.fetchChatImage('/user/images/slow.png', request: request),
      throwsA(isA<StException>().having((e) => e.code, 'code', 'CANCELED')),
    );
    client.close();
  });
}
