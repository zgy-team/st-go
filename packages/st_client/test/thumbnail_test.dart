import 'dart:io';

import 'package:st_client/st_client.dart';
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late String baseUrl;
  late List<String> seen;

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://127.0.0.1:${server.port}';
    seen = [];
    server.listen((req) async {
      seen.add(req.uri.toString());
      final res = req.response;
      if (req.uri.path == '/thumbnail') {
        final file = req.uri.queryParameters['file'];
        if (file == 'ok.png') {
          res.statusCode = 200;
          res.headers.contentType = ContentType('image', 'png');
          res.add(const [1, 2, 3, 4]);
        } else if (file == 'redirect.png') {
          res.statusCode = 302;
          res.headers.set('location', '/__auth/login');
        } else {
          res.statusCode = 404;
        }
      } else {
        res.statusCode = 404;
      }
      await res.close();
    });
  });

  tearDownAll(() => server.close(force: true));

  test('thumbnail 带 query 取字节，404/302/非法文件名返回 null', () async {
    final client = SillyTavernClient(baseUrl: baseUrl);
    final ok = await client.thumbnail(file: 'ok.png');
    expect(ok, [1, 2, 3, 4]);
    expect(seen.last, '/thumbnail?type=avatar&file=ok.png');
    expect(await client.thumbnail(file: 'gone.png'), isNull);
    expect(await client.thumbnail(file: 'redirect.png'), isNull);
    final before = seen.length;
    expect(await client.thumbnail(file: 'a/b.png'), isNull);
    expect(await client.thumbnail(file: ''), isNull);
    expect(await client.thumbnail(file: 'ok.png', type: 'text'), isNull);
    expect(seen.length, before);
    client.close();
  });
}
