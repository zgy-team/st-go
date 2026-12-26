import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

Future<String> _newPath(String name) async {
  final dir = await Directory.systemTemp.createTemp('stgo_kv_${name}_');
  addTearDown(() async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // Windows 上 FFI 句柄释放可能稍有延迟，临时目录由系统回收。
    }
  });
  return p.join(dir.path, 'cache.db');
}

Future<void> _corruptKv(
  String path,
  String key,
  String account,
  String payload,
) async {
  final raw = await databaseFactory.openDatabase(path);
  try {
    final changed = await raw.update(
      'kv',
      {'json': payload},
      where: 'key = ? AND account = ?',
      whereArgs: [key, account],
    );
    expect(changed, 1);
  } finally {
    await raw.close();
  }
}

class _OfflineClient extends SillyTavernClient {
  _OfflineClient() : super(baseUrl: 'https://chat.example');

  @override
  Future<List<CharacterCard>> charactersAll() async {
    throw const StException(StChannel.network, 'OFFLINE');
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('损坏 KV JSON 按缓存未命中处理，健康键与其他账号不受影响且写入可自愈', () async {
    final path = await _newPath('decode');
    final db = await AppDb.open(path: path);
    final styleKey = readerStyleKvKey('https://chat.example');
    await db.saveKv('setting|theme_mode', 'dark');
    await db.saveKv(styleKey, {
      'fontSize': 22.0,
      'lineHeight': 1.5,
    }, account: 'alice');
    await db.saveKv('chars|https://chat.example|alice', [
      {'avatar': 'alice.png', 'name': 'Alice'},
    ], account: 'alice');
    await db.close();

    await _corruptKv(path, 'setting|theme_mode', '', '{not-json');
    await _corruptKv(
      path,
      'chars|https://chat.example|alice',
      'alice',
      '{"truncated":',
    );

    final reopened = await AppDb.open(path: path);
    addTearDown(reopened.close);

    // 旧实现会在此直接抛 FormatException，主入口读取主题即崩溃。
    expect(await reopened.loadKv('setting|theme_mode'), isNull);
    expect(
      await reopened.loadKv(
        'chars|https://chat.example|alice',
        account: 'alice',
      ),
      isNull,
    );
    // 其他健康行、其他账号的缓存不受损坏行影响。
    expect((await reopened.loadKv(styleKey, account: 'alice'))?.value, {
      'fontSize': 22.0,
      'lineHeight': 1.5,
    });
    expect(await reopened.loadKv('chars|https://chat.example|alice'), isNull);

    // 下一次成功写入直接覆盖坏值，不需要手工删库。
    await reopened.saveKv('setting|theme_mode', 'light');
    await reopened.saveKv('chars|https://chat.example|alice', [
      {'avatar': 'bob.png', 'name': 'Bob'},
    ], account: 'alice');
    expect((await reopened.loadKv('setting|theme_mode'))?.value, 'light');
    expect(
      (await reopened.loadKv(
        'chars|https://chat.example|alice',
        account: 'alice',
      ))?.value,
      [
        {'avatar': 'bob.png', 'name': 'Bob'},
      ],
    );
    await reopened.close();
  });

  test('离线加载角色遇到损坏的角色缓存时保留网络错误语义，不泄漏 FormatException', () async {
    final path = await _newPath('repo');
    final db = await AppDb.open(path: path);
    await db.saveKv('chars|https://chat.example|u', [
      {'avatar': 'alice.png', 'name': 'Alice'},
    ], account: 'u');
    await db.close();

    await _corruptKv(
      path,
      'chars|https://chat.example|u',
      'u',
      '{broken-cache',
    );

    final reopened = await AppDb.open(path: path);
    addTearDown(reopened.close);
    final client = _OfflineClient();
    addTearDown(client.close);
    final repo = StRepository(client: client, db: reopened, account: 'u');

    // 旧实现由 loadKv 抛 FormatException，绕过 loadCharacters 的 StException 回退分支。
    await expectLater(
      repo.loadCharacters(),
      throwsA(isA<StException>().having((e) => e.code, 'code', 'OFFLINE')),
    );
  });
}
