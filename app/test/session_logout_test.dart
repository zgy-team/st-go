import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/core/session_store.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

class _FakeSecure implements SecureKeyValueStore {
  final Map<String, String> values = {};
  bool failRead = false;
  bool failWrite = false;
  bool failDelete = false;

  @override
  Future<String?> read(String key) async {
    if (failRead) throw StateError('keyring locked');
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (failWrite) throw StateError('keyring locked');
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (failDelete) throw StateError('keyring locked');
    values.remove(key);
  }
}

class _AuthServer {
  late HttpServer _server;
  Completer<void>? logoutGate;
  final Completer<void> logoutStarted = Completer<void>();
  int loginCalls = 0;
  int logoutCalls = 0;
  bool failLogin = false;

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((req) async {
      final path = req.uri.path;
      await req.drain<void>();
      if (path == '/csrf-token') {
        req.response.headers.set('set-cookie', 'sid=abc; Path=/; HttpOnly');
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'token': 'tok-1'}));
      } else if (path == '/api/users/login') {
        loginCalls++;
        if (failLogin) {
          req.response.statusCode = 401;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'error': true}));
          await req.response.close();
          return;
        }
        req.response.headers.set('set-cookie', 'sid=new; Path=/; HttpOnly');
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'ok': true}));
      } else if (path == '/api/users/logout') {
        logoutCalls++;
        if (!logoutStarted.isCompleted) logoutStarted.complete();
        final gate = logoutGate;
        if (gate != null) await gate.future;
        req.response.write('');
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });
  }

  Future<void> stop() => _server.close(force: true);
}

StoredSession _authSession(String baseUrl, String handle) => StoredSession(
  baseUrl: baseUrl,
  handle: handle,
  client: <String, Object?>{
    'baseUrl': baseUrl,
    'cookies': <String, Object?>{},
    'csrf': 'tok-1',
  },
);

Future<({Directory dir, _FakeSecure secure, SessionStore store})>
_store() async {
  final dir = await Directory.systemTemp.createTemp('stgo_logout_');
  final secure = _FakeSecure();
  final store = SessionStore(secure: secure, supportDirectory: () async => dir);
  return (dir: dir, secure: secure, store: store);
}

void main() {
  test('clear 删除安全存储失败时抛错并留下注销标记，重启不会恢复旧会话', () async {
    final t = await _store();
    addTearDown(() async {
      if (await t.dir.exists()) await t.dir.delete(recursive: true);
    });
    await t.store.save(_authSession('https://chat.example', 'alice'));
    t.secure.failDelete = true;

    await expectLater(
      t.store.clear(),
      throwsA(
        isA<StException>()
            .having((e) => e.channel, 'channel', StChannel.storage)
            .having((e) => e.code, 'code', 'SECURE_STORAGE_UNAVAILABLE'),
      ),
    );
    expect(t.secure.values['stgo.session.v1'], contains('alice'));
    // 重启时 keyring 仍删不掉：注销标记必须阻止旧账号自动恢复。
    expect(await t.store.load(), isNull);
    expect(t.secure.values['stgo.session.v1'], contains('alice'));

    t.secure.failDelete = false;
    expect(await t.store.load(), isNull);
    expect(t.secure.values['stgo.session.v1'], isNull);
    await t.store.save(_authSession('https://chat.example', 'bob'));
    expect((await t.store.load())?.handle, 'bob');
  });

  test('logout 凭据清理失败要向上报错，重启时不会自动恢复旧账号', () async {
    final t = await _store();
    final server = _AuthServer();
    await server.start();
    addTearDown(() async {
      await server.stop();
      if (await t.dir.exists()) await t.dir.delete(recursive: true);
    });
    await t.store.save(_authSession(server.baseUrl, 'alice'));
    final saved = await t.store.load();
    expect(saved, isNotNull);
    t.secure.failDelete = true;
    final container = ProviderContainer.test(
      overrides: [
        sessionStoreProvider.overrideWithValue(t.store),
        initialSessionProvider.overrideWithValue(saved),
      ],
    );
    container.listen(sessionProvider, (_, _) {});
    expect(container.read(sessionProvider).handle, 'alice');

    await expectLater(
      container.read(sessionProvider.notifier).logout(),
      throwsA(
        isA<StException>()
            .having((e) => e.channel, 'channel', StChannel.storage)
            .having((e) => e.code, 'code', 'SECURE_STORAGE_UNAVAILABLE'),
      ),
    );
    expect(container.read(sessionProvider).loggedIn, isFalse);

    // 模拟杀进程重启：即使 keyring 仍保留旧凭据，也不能自动激活。
    final restarted = ProviderContainer.test(
      overrides: [
        sessionStoreProvider.overrideWithValue(t.store),
        initialSessionProvider.overrideWithValue(await t.store.load()),
      ],
    );
    restarted.listen(sessionProvider, (_, _) {});
    expect(restarted.read(sessionProvider).loggedIn, isFalse);
    expect(restarted.read(sessionProvider).handle, isNull);
  });

  test('注销标记与残留 legacy 明文并存时不会迁移旧账号', () async {
    final t = await _store();
    addTearDown(() async {
      if (await t.dir.exists()) await t.dir.delete(recursive: true);
    });
    await t.store.save(_authSession('https://chat.example', 'alice'));
    final stored = jsonDecode(t.secure.values['stgo.session.v1']!) as Map;
    final sessionId = stored['session_id'] as String;

    // 模拟注销时安全存储已清、但旧版明文文件删除失败后进程中断：
    // 标记与无会话的安全存储并存，绝不能让 load 回退迁移残留的 legacy 明文。
    t.secure.values.remove('stgo.session.v1');
    await File('${t.dir.path}/session.json').writeAsString(
      jsonEncode(_authSession('https://chat.example', 'legacy-old').toJson()),
    );
    await File('${t.dir.path}/logout.marker')
        .writeAsString(jsonEncode({'retired': sessionId}));

    expect(await t.store.load(), isNull, reason: '残留 legacy 明文不得绕过注销墓碑');
    expect(await File('${t.dir.path}/session.json').exists(), isFalse);
    expect(await File('${t.dir.path}/logout.marker').exists(), isFalse);
  });

  test('旧注销晚到不会清掉重新登录的新账号会话', () async {
    final t = await _store();
    final server = _AuthServer()..logoutGate = Completer<void>();
    await server.start();
    addTearDown(() async {
      if (!server.logoutGate!.isCompleted) server.logoutGate!.complete();
      await server.stop();
      if (await t.dir.exists()) await t.dir.delete(recursive: true);
    });
    await t.store.save(_authSession(server.baseUrl, 'alice'));
    final container = ProviderContainer.test(
      overrides: [
        sessionStoreProvider.overrideWithValue(t.store),
        initialSessionProvider.overrideWithValue(await t.store.load()),
      ],
    );
    container.listen(sessionProvider, (_, _) {});
    final notifier = container.read(sessionProvider.notifier);

    final oldLogout = notifier.logout();
    await server.logoutStarted.future;
    expect(container.read(sessionProvider).loggedIn, isFalse);

    // 旧 /logout 仍在飞，用户已在登录页登录了账号 B。
    await notifier.login(
      baseUrl: server.baseUrl,
      handle: 'bob',
      password: 'pw-bob',
    );
    expect(container.read(sessionProvider).handle, 'bob');
    expect((await t.store.load())?.handle, 'bob');

    server.logoutGate!.complete();
    await oldLogout;
    expect(
      (await t.store.load())?.handle,
      'bob',
      reason: '旧账号注销的尾部清理不能删除新账号凭据',
    );
    expect(server.loginCalls, 1);
    expect(server.logoutCalls, 1);

    final restarted = ProviderContainer.test(
      overrides: [
        sessionStoreProvider.overrideWithValue(t.store),
        initialSessionProvider.overrideWithValue(await t.store.load()),
      ],
    );
    restarted.listen(sessionProvider, (_, _) {});
    expect(restarted.read(sessionProvider).handle, 'bob');
  });

  test('旧注销在飞时新登录失败，仍清理旧会话且重启不会复活', () async {
    final t = await _store();
    final server = _AuthServer()
      ..logoutGate = Completer<void>()
      ..failLogin = true;
    await server.start();
    addTearDown(() async {
      if (!server.logoutGate!.isCompleted) server.logoutGate!.complete();
      await server.stop();
      if (await t.dir.exists()) await t.dir.delete(recursive: true);
    });
    await t.store.save(_authSession(server.baseUrl, 'alice'));
    final container = ProviderContainer.test(
      overrides: [
        sessionStoreProvider.overrideWithValue(t.store),
        initialSessionProvider.overrideWithValue(await t.store.load()),
      ],
    );
    container.listen(sessionProvider, (_, _) {});
    final notifier = container.read(sessionProvider.notifier);

    final oldLogout = notifier.logout();
    await server.logoutStarted.future;
    expect(container.read(sessionProvider).loggedIn, isFalse);

    // 旧 /logout 仍在飞，用户尝试登录账号 B 但凭据被拒绝。
    await expectLater(
      notifier.login(
        baseUrl: server.baseUrl,
        handle: 'bob',
        password: 'wrong-password',
      ),
      throwsA(isA<StException>()),
    );
    expect(server.loginCalls, 1);
    expect(container.read(sessionProvider).loggedIn, isFalse);

    server.logoutGate!.complete();
    await oldLogout;
    expect(await t.store.load(), isNull, reason: '失败的 B 登录不能使旧注销跳过 A 凭据清理');
    expect(
      t.secure.values['stgo.session.v1'],
      isNull,
      reason: '旧会话安全存储凭据必须真正删除',
    );

    final restarted = ProviderContainer.test(
      overrides: [
        sessionStoreProvider.overrideWithValue(t.store),
        initialSessionProvider.overrideWithValue(await t.store.load()),
      ],
    );
    restarted.listen(sessionProvider, (_, _) {});
    expect(restarted.read(sessionProvider).loggedIn, isFalse);
    expect(restarted.read(sessionProvider).handle, isNull);
  });

  test('旧注销在飞时新登录失败且凭据删除失败，仍向上报错且旧会话不激活', () async {
    final t = await _store();
    final server = _AuthServer()
      ..logoutGate = Completer<void>()
      ..failLogin = true;
    await server.start();
    addTearDown(() async {
      if (!server.logoutGate!.isCompleted) server.logoutGate!.complete();
      await server.stop();
      if (await t.dir.exists()) await t.dir.delete(recursive: true);
    });
    await t.store.save(_authSession(server.baseUrl, 'alice'));
    final container = ProviderContainer.test(
      overrides: [
        sessionStoreProvider.overrideWithValue(t.store),
        initialSessionProvider.overrideWithValue(await t.store.load()),
      ],
    );
    container.listen(sessionProvider, (_, _) {});
    final notifier = container.read(sessionProvider.notifier);
    t.secure.failDelete = true;

    final oldLogout = notifier.logout();
    await server.logoutStarted.future;
    await expectLater(
      notifier.login(
        baseUrl: server.baseUrl,
        handle: 'bob',
        password: 'wrong-password',
      ),
      throwsA(isA<StException>()),
    );
    server.logoutGate!.complete();
    await expectLater(
      oldLogout,
      throwsA(
        isA<StException>()
            .having((e) => e.channel, 'channel', StChannel.storage)
            .having((e) => e.code, 'code', 'SECURE_STORAGE_UNAVAILABLE'),
      ),
    );
    expect(container.read(sessionProvider).loggedIn, isFalse);
    // 删除失败但旧 token 墓碑已落盘，重启加载绝不激活旧凭据。
    expect(await t.store.load(), isNull);
    expect(t.secure.values['stgo.session.v1'], contains('alice'));

    t.secure.failDelete = false;
    expect(await t.store.load(), isNull);
    expect(t.secure.values['stgo.session.v1'], isNull);
  });
}
