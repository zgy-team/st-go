import 'dart:convert';
import 'dart:io';

import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:test/test.dart';

/// 记录每个请求：方法、路径、csrf 头、cookie 头、body。
class _Req {
  _Req(this.method, this.path, this.headers, this.body);
  final String method;
  final String path;
  final HttpHeaders headers;
  final String body;

  String? get csrf => headers.value('x-csrf-token');
  String? get cookie => headers.value('cookie');
}

void main() {
  late HttpServer server;
  late String baseUrl;
  late List<_Req> log;
  var sessionCookie = 'session=s1';
  var csrf = 'tok-1';
  var charactersStatus = 200;

  Future<void> respond(
    HttpResponse res,
    Object? body, {
    int status = 200,
    List<String> setCookie = const [],
  }) async {
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    if (setCookie.isNotEmpty) res.headers.set('set-cookie', setCookie);
    res.write(jsonEncode(body));
    await res.close();
  }

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://127.0.0.1:${server.port}';
    log = [];
    server.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      log.add(_Req(req.method, req.uri.path, req.headers, body));
      final path = req.uri.path;
      if (req.method == 'GET' && path == '/csrf-token') {
        await respond(
          req.response,
          {'token': csrf},
          setCookie: ['$sessionCookie; Path=/; HttpOnly'],
        );
      } else if (path == '/api/users/login') {
        final data = jsonDecode(body) as Map;
        if (data['handle'] != 'u' || data['password'] != 'p') {
          await respond(req.response, {'error': true}, status: 403);
          return;
        }
        sessionCookie = 'session=s2';
        csrf = 'tok-2';
        await respond(
          req.response,
          {'handle': 'u'},
          setCookie: ['$sessionCookie; Path=/; HttpOnly'],
        );
      } else if (path == '/api/characters/all') {
        if (charactersStatus != 200) {
          await respond(req.response, {
            'error': true,
          }, status: charactersStatus);
          return;
        }
        await respond(req.response, [
          {
            'avatar': 'Alice.png',
            'name': 'Alice',
            'chat': 'Alice - 2026-12-24',
            'description': 'desc',
            'first_mes': 'hi',
            'tags': ['t1'],
            'fav': true,
            'date_last_chat': 1700000000000,
            'chat_size': 3,
            'data': {'name': 'Alice', 'creator': 'me', 'extensions': {}},
          },
        ]);
      } else if (path == '/api/characters/chats') {
        final data = jsonDecode(body) as Map;
        if (data['avatar_url'] == 'Empty.png') {
          await respond(req.response, {'error': true});
          return;
        }
        await respond(req.response, [
          {
            'file_id': 'Alice - 2026-12-24',
            'file_name': 'Alice - 2026-12-24.jsonl',
            'file_size': '1.2 kB',
            'chat_items': 3,
            'mes': '…最后一句',
            'last_mes': 1700000000000,
          },
        ]);
      } else if (path == '/api/chats/get') {
        final data = jsonDecode(body) as Map;
        expect(data['file_name'], isNot(endsWith('.jsonl')));
        await respond(req.response, [
          {'chat_metadata': {}, 'user_name': 'u', 'character_name': 'Alice'},
          {
            'name': 'Alice',
            'is_user': false,
            'send_date': 'December 24, 2026 10:00pm',
            'mes': 'hello **world**',
            'swipe_id': 0,
            'swipes': ['hello **world**'],
            'extra': {'type': 'test'},
          },
          {
            'name': 'u',
            'is_user': true,
            'send_date': 'December 24, 2026 10:01pm',
            'mes': 'hi',
            'swipe_id': 1,
            'swipes': ['hi', 'hey'],
            'extra': {'type': 'test'},
          },
          {'is_system': true, 'mes': ''},
          {'mes': 123},
        ]);
      } else {
        await respond(req.response, {'error': true}, status: 404);
      }
    });
  });

  tearDownAll(() async {
    await server.close(force: true);
  });

  setUp(() {
    log.clear();
    sessionCookie = 'session=s1';
    csrf = 'tok-1';
    charactersStatus = 200;
  });

  test('normalizeBaseUrl 去尾斜杠、补 https', () {
    expect(
      SillyTavernClient.normalizeBaseUrl('st.example.com/'),
      'https://st.example.com',
    );
    expect(SillyTavernClient.normalizeBaseUrl('http://a:1//'), 'http://a:1');
  });

  test('登录 + csrf + cookie + 三个接口', () async {
    final client = SillyTavernClient(baseUrl: baseUrl);
    await client.login(handle: 'u', password: 'p');

    final loginReq = log.firstWhere((r) => r.path == '/api/users/login');
    expect(loginReq.csrf, 'tok-1');
    expect(loginReq.cookie, contains('session=s1'));

    final chars = await client.charactersAll();
    expect(chars, hasLength(1));
    expect(chars.first.avatar, 'Alice.png');
    expect(chars.first.chat, 'Alice - 2026-12-24');
    expect(chars.first.fav, isTrue);
    expect(chars.first.tags, ['t1']);
    expect(chars.first.creator, 'me');

    final charsReq = log.firstWhere((r) => r.path == '/api/characters/all');
    expect(
      charsReq.cookie,
      contains('session=s2'),
      reason: '登录后的新 cookie 要自动带上',
    );
    expect(charsReq.csrf, 'tok-2', reason: '登录后重新取的 csrf');

    final chats = await client.characterChats('Alice.png');
    expect(chats, hasLength(1));
    expect(chats.first.fileId, 'Alice - 2026-12-24');
    expect(chats.first.fileName, endsWith('.jsonl'));
    expect(chats.first.chatItems, 3);

    final empty = await client.characterChats('Empty.png');
    expect(empty, isEmpty, reason: '{error:true} 视为空列表');

    final msgs = await client.chatGet(
      avatar: 'Alice.png',
      chat: 'Alice - 2026-12-24.jsonl',
    );
    expect(msgs, hasLength(3), reason: '系统楼 mes 是字符串，与插件同语义保留');
    expect(msgs[2].isSystem, isTrue);
    expect(msgs[2].mes, isEmpty);
    expect(msgs[0].mes, 'hello **world**');
    expect(msgs[0].isUser, isFalse);
    expect(msgs[0].extraType, 'test');
    expect(msgs[1].isUser, isTrue);
    expect(msgs[1].swipeId, 1);
    expect(msgs[1].swipes, ['hi', 'hey']);

    client.close();
  });

  test('账号密码错误 → INVALID_CREDENTIALS', () async {
    final client = SillyTavernClient(baseUrl: baseUrl);
    try {
      await client.login(handle: 'u', password: 'bad');
      fail('should throw');
    } on StException catch (e) {
      expect(e.code, 'INVALID_CREDENTIALS');
      expect(e.userMessage, contains('密码'));
    }
    client.close();
  });

  test('401/403 映射到 HTTP 状态（界面提示重新登录）', () async {
    final client = SillyTavernClient(baseUrl: baseUrl);
    await client.login(handle: 'u', password: 'p');
    charactersStatus = 401;
    try {
      await client.charactersAll();
      fail('should throw');
    } on StException catch (e) {
      expect(e.code, 'HTTP');
      expect(e.statusCode, 401);
      expect(e.userMessage, contains('重新登录'));
    }
    client.close();
  });

  test('会话导出/还原后可直接带 cookie 与 csrf', () async {
    final client = SillyTavernClient(baseUrl: baseUrl);
    await client.login(handle: 'u', password: 'p');
    final saved = client.exportSession();
    client.close();

    final again = SillyTavernClient(baseUrl: baseUrl);
    again.restoreSession(saved);
    log.clear();
    final chars = await again.charactersAll();
    expect(chars, hasLength(1));
    final req = log.firstWhere((r) => r.path == '/api/characters/all');
    expect(req.cookie, contains('session=s2'));
    expect(req.csrf, 'tok-2');
    again.close();
  });

  test('连接失败 → NO_ROUTE', () async {
    final client = SillyTavernClient(baseUrl: 'http://127.0.0.1:1');
    try {
      await client.charactersAll();
      fail('should throw');
    } on StException catch (e) {
      expect(e.code, 'NO_ROUTE');
    }
    client.close();
  });
}
