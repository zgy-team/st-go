import 'dart:convert';
import 'dart:io';

import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late String baseUrl;
  var sawCsrf = false;
  var shape = 'direct';

  setUp(() async {
    sawCsrf = false;
    shape = 'direct';
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final path = request.uri.path;
      await request.drain<void>();
      if (path == '/csrf-token') {
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'token': 'tok-$shape'}));
      } else if (path == '/api/users/login') {
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'handle': 'alice'}));
      } else if (path == '/api/settings/get') {
        sawCsrf = request.headers.value('x-csrf-token') == 'tok-$shape';
        request.response.headers.contentType = ContentType.json;
        final settings = {
          'extension_settings': {
            'regex': [
              {
                'id': 'r1',
                'findRegex': '/猫/g',
                'replaceString': '狗',
                'markdownOnly': true,
                'placement': [2],
              },
            ],
          },
        };
        if (shape == 'wrapped') {
          request.response.write(jsonEncode({'settings': settings}));
        } else if (shape == 'bad') {
          request.response.write(jsonEncode([1, 2, 3]));
        } else {
          request.response.write(jsonEncode(settings));
        }
      } else {
        request.response.statusCode = 404;
        request.response.write('not found');
      }
      await request.response.close();
    });
  });

  tearDown(() => server.close(force: true));

  test('settingsGet sends csrf and parses direct settings object', () async {
    final client = SillyTavernClient(baseUrl: baseUrl);
    await client.login(handle: 'alice', password: 'pw');
    final settings = await client.settingsGet();
    expect(sawCsrf, isTrue);
    expect(settings['extension_settings'], isA<Map>());
    client.close();
  });

  test('settingsGet unwraps nested settings wrapper', () async {
    shape = 'wrapped';
    final client = SillyTavernClient(baseUrl: baseUrl);
    await client.login(handle: 'alice', password: 'pw');
    final settings = await client.settingsGet();
    expect(sawCsrf, isTrue);
    expect(settings['extension_settings'], isA<Map>());
    client.close();
  });

  test('settingsGet rejects non-object response', () async {
    shape = 'bad';
    final client = SillyTavernClient(baseUrl: baseUrl);
    await client.login(handle: 'alice', password: 'pw');
    await expectLater(
      client.settingsGet(),
      throwsA(isA<StException>().having((e) => e.code, 'code', 'BAD_RESPONSE')),
    );
    client.close();
  });
}
