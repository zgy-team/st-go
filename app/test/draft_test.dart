import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_go/core/app_db.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('AppDb：draft 按服务器/角色/聊天隔离、可改写可删，v2 库升级到 v3', () async {
    final dir = await Directory.systemTemp.createTemp('stgo_draft_');
    final path = p.join(dir.path, 'v2.db');
    // 造一个 2 版空库（没有 draft 表），验证 onUpgrade 补表。
    final old = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(version: 2),
    );
    await old.close();

    final db = await AppDb.open(path: path);
    expect(await db.loadDraft('u', 'a.png', 'c1'), isNull);

    await db.saveDraft('u', 'a.png', 'c1', '草稿一', updatedAt: 5);
    await db.saveDraft('u', 'a.png', 'c2', '草稿二');
    await db.saveDraft('u', 'b.png', 'c1', '别人的草稿');
    await db.saveDraft('v', 'a.png', 'c1', '另一个服务器');
    final d1 = await db.loadDraft('u', 'a.png', 'c1');
    expect(d1?.text, '草稿一');
    expect(d1?.updatedAt, 5);
    expect((await db.loadDraft('u', 'a.png', 'c2'))?.text, '草稿二');
    expect((await db.loadDraft('u', 'b.png', 'c1'))?.text, '别人的草稿');
    expect((await db.loadDraft('v', 'a.png', 'c1'))?.text, '另一个服务器');
    expect(await db.loadDraft('u', 'a.png', 'c3'), isNull);

    // 同一聊天再次保存是覆盖，不是第二条。
    await db.saveDraft('u', 'a.png', 'c1', '改过');
    expect((await db.loadDraft('u', 'a.png', 'c1'))?.text, '改过');

    await db.deleteDraft('u', 'a.png', 'c1');
    expect(await db.loadDraft('u', 'a.png', 'c1'), isNull);
    expect((await db.loadDraft('u', 'a.png', 'c2'))?.text, '草稿二');

    await db.close();
    dir.deleteSync(recursive: true);
  });
}
