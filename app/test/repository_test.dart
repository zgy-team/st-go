import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/repository.dart';

/// 一组假 SillyTavern 接口，覆盖登录、角色、聊天列表、聊天快照四个路径。
class _FakeServer {
  late HttpServer _server;
  final List<String> seenCsrf = [];
  int chatGetCalls = 0;

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> stop() => _server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    final body = await utf8.decoder.bind(req).join();
    final csrf = req.headers.value('x-csrf-token') ?? '';
    if (path == '/csrf-token') {
      req.response.headers.set('set-cookie', 'sid=abc; Path=/; HttpOnly');
      req.response.write(jsonEncode({'token': 'tok-1'}));
    } else if (path == '/api/users/login') {
      final ok =
          csrf == 'tok-1' &&
          jsonDecode(body)['handle'] == 'u' &&
          jsonDecode(body)['password'] == 'p';
      req.response.statusCode = ok ? 200 : 403;
      req.response.headers.set('set-cookie', 'sid=new; Path=/; HttpOnly');
      req.response.write(jsonEncode(ok ? {'ok': true} : {'error': 'bad'}));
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
            'mes': 'hello',
            'last_mes': 1700000000001,
          },
        ]),
      );
    } else if (path == '/api/chats/get') {
      chatGetCalls++;
      final decoded = jsonDecode(body) as Map;
      expect(decoded['file_name'], 'chat1');
      req.response.write(
        jsonEncode([
          {'chat_metadata': {}, 'user_name': 'u', 'character_name': 'Alice'},
          {
            'name': 'Alice',
            'is_user': false,
            'send_date': '2026-12-24 22:00',
            'mes': '**hello**',
            'swipe_id': 0,
            'swipes': ['**hello**'],
            'extra': {},
          },
        ]),
      );
    } else {
      req.response.statusCode = 404;
    }
    await req.response.close();
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('仓库：登录后拉角色/聊天列表/快照，断网后全部回退缓存', () async {
    final server = _FakeServer();
    await server.start();
    final db = await AppDb.open(path: inMemoryDatabasePath);
    final client = SillyTavernClient(baseUrl: server.baseUrl);
    final repo = StRepository(client: client, db: db, account: 'u');

    await client.login(handle: 'u', password: 'p');

    final chars = await repo.loadCharacters();
    expect(chars, hasLength(1));
    expect(chars.first.name, 'Alice');
    expect(chars.first.chat, 'chat1');

    final chats = await repo.loadCharacterChats('alice.png');
    expect(chats, hasLength(1));
    expect(chats.first.fileName, 'chat1.jsonl');

    expect(await repo.cachedChat('alice.png', 'chat1.jsonl'), isNull);
    final fresh = await repo.fetchChat('alice.png', 'chat1.jsonl');
    expect(fresh, hasLength(1));
    expect(fresh.first.mes, '**hello**');

    final cached = await repo.cachedChat('alice.png', 'chat1.jsonl');
    expect(cached, isNotNull);
    expect(cached!.messages, hasLength(1));
    expect(cached.messages.first.mes, '**hello**');

    // 断网：网络类错误回退缓存。
    await server.stop();
    final offlineChars = await repo.loadCharacters();
    expect(offlineChars.single.name, 'Alice');
    final offlineChats = await repo.loadCharacterChats('alice.png');
    expect(offlineChats.single.fileName, 'chat1.jsonl');

    // fetchChat 断网抛 StException，但缓存还在。
    await expectLater(
      repo.fetchChat('alice.png', 'chat1.jsonl'),
      throwsA(isA<StException>()),
    );
    final stillCached = await repo.cachedChat('alice.png', 'chat1.jsonl');
    expect(stillCached!.messages.single.mes, '**hello**');

    // 设置键值（主题）也能落盘读回。
    await db.saveKv('setting|theme_mode', 'dark');
    expect((await db.loadKv('setting|theme_mode'))?.value, 'dark');

    client.close();
    await db.close();
  });
}
