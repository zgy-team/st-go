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
}
