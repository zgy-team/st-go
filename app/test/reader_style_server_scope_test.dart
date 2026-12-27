import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/reader_style.dart';
import 'package:st_go/core/session_store.dart';
import 'package:st_go/state/providers.dart';

const _baseA = 'https://a.example';
const _baseB = 'https://b.example';
const _handle = 'alice';

String _serverKey(String baseUrl) => readerStyleKvKey(baseUrl);

ProviderContainer _container(AppDb db, String baseUrl) =>
    ProviderContainer.test(
      overrides: [
        appDbProvider.overrideWithValue(db),
        initialSessionProvider.overrideWithValue(
          StoredSession(
            baseUrl: baseUrl,
            handle: _handle,
            client: {
              'baseUrl': baseUrl,
              'cookies': <String, Object?>{},
              'csrf': 'tok',
            },
          ),
        ),
      ],
    );

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 30));

Future<String> _newPath() async {
  final dir = await Directory.systemTemp.createTemp('stgo_style_server_');
  addTearDown(() async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // Windows 上 FFI 句柄释放可能稍有延迟，临时目录由系统回收。
    }
  });
  return p.join(dir.path, 'stgo.db');
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('阅读样式：同一账号在不同服务器互不串用，重开后各自保持', () async {
    final path = await _newPath();
    final db = await AppDb.open(path: path);
    final containerA = _container(db, _baseA);
    containerA.listen(readerStyleProvider, (_, _) {});
    await _settle();
    expect(containerA.read(readerStyleProvider), const ReaderStyle());

    await containerA.read(readerStyleProvider.notifier).setFontSize(22);
    await containerA.read(readerStyleProvider.notifier).setLineHeight(1.8);
    expect(
      containerA.read(readerStyleProvider),
      const ReaderStyle(fontSize: 22, lineHeight: 1.8),
    );
    containerA.dispose();
    await db.close();

    final reopened = await AppDb.open(path: path);
    addTearDown(reopened.close);

    // 旧实现只按账号列隔离，B 服务器会直接读到 A 刚保存的 22/1.8。
    final containerB = _container(reopened, _baseB);
    containerB.listen(readerStyleProvider, (_, _) {});
    await _settle();
    final leaked = containerB.read(readerStyleProvider);
    expect(leaked.fontSize, 15, reason: '同一账号在另一服务器必须先使用默认字号，不能继承 A 的 22');
    expect(leaked.lineHeight, 1.45, reason: '同一账号在另一服务器必须先使用默认行高，不能继承 A 的 1.8');
    expect(leaked, const ReaderStyle());

    await containerB.read(readerStyleProvider.notifier).setFontSize(16);
    await containerB.read(readerStyleProvider.notifier).setLineHeight(1.6);
    containerB.dispose();

    expect(
      (await reopened.loadKv(_serverKey(_baseA), account: _handle))?.value,
      {'font': 22.0, 'line': 1.8, 'para': 1.2},
    );
    expect(
      (await reopened.loadKv(_serverKey(_baseB), account: _handle))?.value,
      {'font': 16.0, 'line': 1.6, 'para': 1.2},
    );

    final containerAAgain = _container(reopened, _baseA);
    containerAAgain.listen(readerStyleProvider, (_, _) {});
    await _settle();
    expect(
      containerAAgain.read(readerStyleProvider),
      const ReaderStyle(fontSize: 22, lineHeight: 1.8),
    );
    containerAAgain.dispose();

    final containerBAgain = _container(reopened, _baseB);
    containerBAgain.listen(readerStyleProvider, (_, _) {});
    await _settle();
    expect(
      containerBAgain.read(readerStyleProvider),
      const ReaderStyle(fontSize: 16, lineHeight: 1.6),
    );
    containerBAgain.dispose();

    expect(
      await reopened.loadKv('setting|reader_style', account: _handle),
      isNull,
      reason: '新写入只使用含服务器身份的键，不再共用旧的无服务器键',
    );
  });

  test('阅读样式：服务器身份不明的旧键保留但不自动认领', () async {
    final path = await _newPath();
    final db = await AppDb.open(path: path);
    await db.saveKv('setting|reader_style', {
      'font': 22.0,
      'line': 1.8,
    }, account: _handle);
    await db.close();

    final reopened = await AppDb.open(path: path);
    addTearDown(reopened.close);
    final container = _container(reopened, _baseA);
    container.listen(readerStyleProvider, (_, _) {});
    await _settle();
    final inherited = container.read(readerStyleProvider);
    expect(
      inherited.fontSize,
      15,
      reason: '旧键无法证明属于哪个服务器，不得把其中的 22 自动归属给当前登录服务器',
    );
    expect(inherited.lineHeight, 1.45);
    expect(inherited, const ReaderStyle());
    expect(
      (await reopened.loadKv('setting|reader_style', account: _handle))?.value,
      {'font': 22.0, 'line': 1.8},
      reason: '迁移前的旧行保持原样，不删除也不改写',
    );

    await container.read(readerStyleProvider.notifier).setFontSize(18);
    expect(
      (await reopened.loadKv(_serverKey(_baseA), account: _handle))?.value,
      {'font': 18.0, 'line': 1.45, 'para': 1.2},
    );
    expect(
      (await reopened.loadKv('setting|reader_style', account: _handle))?.value,
      {'font': 22.0, 'line': 1.8},
    );
    container.dispose();
  });
}
