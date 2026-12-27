import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:st_go/core/session_store.dart';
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

StoredSession _session(String handle) => StoredSession(
  baseUrl: 'https://chat.example',
  handle: handle,
  client: {
    'baseUrl': 'https://chat.example',
    'cookies': [
      {'name': 'session', 'value': 'secret-$handle'},
    ],
    'csrf': 'csrf-$handle',
  },
);

void main() {
  late Directory dir;
  late _FakeSecure secure;
  late SessionStore store;
  late File legacy;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('stgo_session_');
    secure = _FakeSecure();
    store = SessionStore(secure: secure, supportDirectory: () async => dir);
    legacy = File(p.join(dir.path, 'session.json'));
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('安全存储往返，且不再写明文 session.json', () async {
    final s = _session('alice');
    await store.save(s);
    expect(await legacy.exists(), isFalse);
    final loaded = await store.load();
    expect(loaded, isNotNull);
    expect(loaded!.handle, 'alice');
    expect(loaded.baseUrl, 'https://chat.example');
    expect(loaded.client['csrf'], 'csrf-alice');
  });

  test('安全存储写失败：抛错且绝不静默写明文', () async {
    secure.failWrite = true;
    await expectLater(
      store.save(_session('alice')),
      throwsA(
        isA<StException>()
            .having((e) => e.channel, 'channel', StChannel.storage)
            .having((e) => e.code, 'code', 'SECURE_STORAGE_UNAVAILABLE'),
      ),
    );
    expect(await legacy.exists(), isFalse);
    expect(secure.values, isEmpty);
  });

  test('安全存储读失败：不读取也不激活遗留明文', () async {
    await legacy.writeAsString(
      jsonEncode({
        'base_url': 'https://chat.example',
        'handle': 'legacy',
        'client': {'baseUrl': 'https://chat.example'},
      }),
    );
    secure.failRead = true;
    expect(await store.load(), isNull);
    expect(await legacy.exists(), isTrue);
  });

  test('旧明文会话仅在成功迁移进安全存储后删除并激活', () async {
    const raw = {
      'base_url': 'https://chat.example',
      'handle': 'legacy',
      'client': {'baseUrl': 'https://chat.example', 'csrf': 'csrf-legacy'},
    };
    await legacy.writeAsString(jsonEncode(raw));

    final loaded = await store.load();
    expect(loaded?.handle, 'legacy');
    expect(await legacy.exists(), isFalse);
    expect(secure.values['stgo.session.v1'], contains('legacy'));
    // 再读一次走安全存储。
    expect((await store.load())?.handle, 'legacy');
  });

  test('旧明文迁移写入失败：保留旧文件但不把明文会话当已登录', () async {
    await legacy.writeAsString(
      jsonEncode({
        'base_url': 'https://chat.example',
        'handle': 'legacy',
        'client': {'baseUrl': 'https://chat.example'},
      }),
    );
    secure.failWrite = true;
    expect(await store.load(), isNull);
    expect(await legacy.exists(), isTrue);
    expect(secure.values, isEmpty);
  });

  test('clear 同时清理安全存储与遗留明文', () async {
    await store.save(_session('alice'));
    await legacy.writeAsString(
      '{"base_url":"https://a","handle":"u","client":{}}',
    );
    await store.clear();
    expect(secure.values, isEmpty);
    expect(await legacy.exists(), isFalse);
    expect(await store.load(), isNull);
  });

  test('按旧 sessionId 条件清理只作废旧会话，不删除已落盘的新登录', () async {
    final alice = await store.save(_session('alice'));
    final bob = await store.save(_session('bob'));
    expect(alice.sessionId, isNotNull);
    expect(bob.sessionId, isNotNull);
    expect(bob.sessionId, isNot(alice.sessionId));

    await store.clear(retireSessionId: alice.sessionId);
    expect((await store.load())?.handle, 'bob');
    expect(secure.values['stgo.session.v1'], contains('bob'));

    await store.clear(retireSessionId: bob.sessionId);
    expect(await store.load(), isNull);
    expect(secure.values['stgo.session.v1'], isNull);
  });

  test('按旧 sessionId 条件清理读校验失败时只留旧墓碑并报错，不盲删凭据', () async {
    final alice = await store.save(_session('alice'));
    secure.failRead = true;

    await expectLater(
      store.clear(retireSessionId: alice.sessionId),
      throwsA(
        isA<StException>()
            .having((e) => e.channel, 'channel', StChannel.storage)
            .having((e) => e.code, 'code', 'SECURE_STORAGE_UNAVAILABLE'),
      ),
    );
    expect(secure.values['stgo.session.v1'], contains('alice'));
    expect(
      await File(p.join(dir.path, 'logout.marker')).exists(),
      isTrue,
      reason: '无法校验当前会话时先留下只针对旧 token 的墓碑',
    );

    // 安全存储恢复后，load 发现墓碑与旧 token 匹配，才清理旧凭据。
    secure.failRead = false;
    expect(await store.load(), isNull);
    expect(secure.values['stgo.session.v1'], isNull);
  });

  test('最近服务器只写安全存储：最近在前、去重、最多 5 条且不含账号', () async {
    await store.rememberServer('https://a.example');
    await store.rememberServer('https://b.example');
    await store.rememberServer('https://c.example');
    await store.rememberServer('https://d.example');
    await store.rememberServer('https://e.example');
    await store.rememberServer('https://f.example');
    await store.rememberServer('https://c.example');

    expect(await store.loadRecentServers(), [
      'https://c.example',
      'https://f.example',
      'https://e.example',
      'https://d.example',
      'https://b.example',
    ]);
    expect(await legacy.exists(), isFalse);
    expect(secure.values.keys, ['stgo.recent_servers.v1']);
    expect(secure.values['stgo.recent_servers.v1']!.contains('alice'), isFalse);
  });

  test('最近服务器跳过坏条目；损坏、读失败回退空列表而不崩溃', () async {
    await store.rememberServer('https://ok.example');
    final key = secure.values.keys.single;

    secure.values[key] = jsonEncode([
      ' https://trim.example ',
      42,
      '',
      'https://ok.example',
      'https://trim.example',
    ]);
    expect(await store.loadRecentServers(), [
      'https://trim.example',
      'https://ok.example',
    ]);

    secure.values[key] = '{not-json';
    expect(await store.loadRecentServers(), isEmpty);
    secure.values[key] = '{"unexpected":"object"}';
    expect(await store.loadRecentServers(), isEmpty);

    secure.failRead = true;
    expect(await store.loadRecentServers(), isEmpty);
  });

  test('并发记录最近服务器不会互相覆盖或丢失条目', () async {
    final race = _RaceRecentSecure();
    final raceStore = SessionStore(
      secure: race,
      supportDirectory: () async => dir,
    );
    final first = raceStore.rememberServer('https://a.example');
    await race.firstReadStarted.future;
    final second = raceStore.rememberServer('https://b.example');
    await Future<void>.delayed(Duration.zero);
    race.releaseFirstRead.complete();
    await Future.wait([first, second]);
    expect(await raceStore.loadRecentServers(), [
      'https://b.example',
      'https://a.example',
    ]);
  });

  test('读取最近服务器失败时不覆盖旧列表', () async {
    await store.rememberServer('https://old.example');
    secure.failRead = true;
    await expectLater(
      store.rememberServer('https://new.example'),
      throwsA(isA<StateError>()),
    );
    secure.failRead = false;
    expect(await store.loadRecentServers(), ['https://old.example']);
  });

  test('最近服务器写失败向上抛，不触碰遗留明文会话文件', () async {
    secure.failWrite = true;
    await expectLater(
      store.rememberServer('https://a.example'),
      throwsA(isA<StateError>()),
    );
    expect(await legacy.exists(), isFalse);
  });
}

class _RaceRecentSecure extends _FakeSecure {
  final _firstReadStarted = Completer<void>();
  final _releaseFirstRead = Completer<void>();
  var _recentReadCount = 0;

  Completer<void> get firstReadStarted => _firstReadStarted;
  Completer<void> get releaseFirstRead => _releaseFirstRead;

  @override
  Future<String?> read(String key) async {
    final value = values[key];
    if (key == 'stgo.recent_servers.v1' && _recentReadCount++ == 0) {
      _firstReadStarted.complete();
      await _releaseFirstRead.future;
    }
    return value;
  }
}
