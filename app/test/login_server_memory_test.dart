import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/core/session_store.dart';
import 'package:st_go/state/providers.dart';

class _FakeSecure implements SecureKeyValueStore {
  final Map<String, String> values = {};
  bool failRecentWrite = false;

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    if (failRecentWrite && key == 'stgo.recent_servers.v1') {
      throw StateError('keyring locked for recent servers');
    }
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

Future<HttpServer> _mockSt() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    if (req.uri.path == '/csrf-token') {
      req.response.headers.set('set-cookie', 'sid=abc; Path=/; HttpOnly');
      req.response.write(jsonEncode({'token': 'tok-1'}));
    } else if (req.uri.path == '/api/users/login') {
      req.response.headers.set('set-cookie', 'sid=abc; Path=/; HttpOnly');
      req.response.write(jsonEncode({'ok': true}));
    }
    await req.response.close();
  });
  return server;
}

void main() {
  test('登录成功只记住规范化服务器地址，不含账号或密码；写最近列表失败不阻断登录', () async {
    final dir = await Directory.systemTemp.createTemp('stgo_login_memory_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final secure = _FakeSecure();
    final store = SessionStore(
      secure: secure,
      supportDirectory: () async => dir,
    );
    final server = await _mockSt();
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    final container = ProviderContainer.test(
      overrides: [sessionStoreProvider.overrideWithValue(store)],
    );
    container.listen(sessionProvider, (_, _) {});
    await container
        .read(sessionProvider.notifier)
        .login(
          baseUrl: '$base/',
          handle: 'alice-secret',
          password: 'pw-secret',
        );
    expect(container.read(sessionProvider).loggedIn, isTrue);
    expect(await store.loadRecentServers(), [base]);
    final raw = secure.values['stgo.recent_servers.v1']!;
    expect(raw.contains('alice-secret'), isFalse);
    expect(raw.contains('pw-secret'), isFalse);
    expect(raw.contains('sid=abc'), isFalse);

    final second = await _mockSt();
    addTearDown(() => second.close(force: true));
    secure.failRecentWrite = true;
    final another = ProviderContainer.test(
      overrides: [sessionStoreProvider.overrideWithValue(store)],
    );
    another.listen(sessionProvider, (_, _) {});
    await another
        .read(sessionProvider.notifier)
        .login(
          baseUrl: 'http://127.0.0.1:${second.port}',
          handle: 'bob',
          password: 'pw2',
        );
    expect(another.read(sessionProvider).loggedIn, isTrue);
    expect(await store.loadRecentServers(), [base]);
  });
}
