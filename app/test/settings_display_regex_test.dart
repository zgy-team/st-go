import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:st_client/st_client.dart';
import 'package:st_render_assets/st_render_assets.dart';

void main() {
  late HttpServer server;
  late String baseUrl;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      await request.drain<void>();
      request.response.headers.contentType = ContentType.json;
      if (request.uri.path == '/csrf-token') {
        request.response.write(jsonEncode({'token': 'l3-token'}));
      } else if (request.uri.path == '/api/users/login') {
        request.response.write(jsonEncode({'handle': 'alice'}));
      } else if (request.uri.path == '/api/settings/get') {
        // 真实 SillyTavern 1.19.0 把设置文件 JSON 文本放在 settings 字符串中。
        final settings = {
          'extension_settings': {
            'disabledExtensions': <String>[],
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
        request.response.write(jsonEncode({'settings': jsonEncode(settings)}));
      } else {
        request.response.statusCode = 404;
        request.response.write('not found');
      }
      await request.response.close();
    });
  });

  tearDown(() => server.close(force: true));

  test('真实 ST 1.19 字符串设置经 settingsGet 到显示正则显示阶段生效', () async {
    final client = SillyTavernClient(baseUrl: baseUrl);
    try {
      await client.login(handle: 'alice', password: 'synthetic-pw');
      final config = DisplayRegexConfig.fromSettings(
        await client.settingsGet(),
      );
      expect(config.scripts, hasLength(1));
      expect(
        config.apply(
          '猫猫',
          placement: 2,
          depth: 0,
          characterName: 'C',
          userName: 'U',
        ),
        '狗狗',
      );
    } finally {
      client.close();
    }
  });
}
