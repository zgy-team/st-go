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

  test('AppDb：draft 按服务器+账号+角色+聊天隔离，v3 旧草稿不归属账号', () async {
    final dir = await Directory.systemTemp.createTemp('stgo_draft_');
    final path = p.join(dir.path, 'v3.db');
    // 造一个真正的 v3 旧库，里面存着无法归属账号的旧草稿。
    final old = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 3,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE snapshots(
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              base_url TEXT NOT NULL,
              avatar TEXT NOT NULL,
              chat_file TEXT NOT NULL,
              fetched_at INTEGER NOT NULL,
              UNIQUE(base_url, avatar, chat_file)
            )''');
          await db.execute('''
            CREATE TABLE messages(
              snapshot_id INTEGER NOT NULL,
              idx INTEGER NOT NULL,
              payload TEXT NOT NULL,
              PRIMARY KEY(snapshot_id, idx)
            )''');
          await db.execute('''
            CREATE TABLE kv(
              key TEXT PRIMARY KEY,
              json TEXT NOT NULL,
              fetched_at INTEGER NOT NULL
            )''');
          await db.execute('''
            CREATE TABLE pending_request(
              request_id TEXT PRIMARY KEY,
              base_url TEXT NOT NULL,
              avatar TEXT NOT NULL,
              chat TEXT NOT NULL,
              action TEXT NOT NULL,
              text TEXT NOT NULL,
              epoch TEXT NOT NULL,
              state TEXT NOT NULL,
              job_json TEXT,
              error TEXT NOT NULL DEFAULT '',
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )''');
          await db.execute('''
            CREATE TABLE draft(
              base_url TEXT NOT NULL,
              avatar TEXT NOT NULL,
              chat TEXT NOT NULL,
              text TEXT NOT NULL,
              updated_at INTEGER NOT NULL,
              PRIMARY KEY(base_url, avatar, chat)
            )''');
        },
      ),
    );
    await old.insert('draft', {
      'base_url': 'https://a.example',
      'avatar': 'a.png',
      'chat': 'c1',
      'text': '旧账号不明草稿',
      'updated_at': 1,
    });
    await old.close();

    final db = await AppDb.open(path: path);
    // 旧库草稿账号不明：任何真实账号都读不到，不能自动归属。
    expect(await db.loadDraft('https://a.example', 'u', 'a.png', 'c1'), isNull);

    const base = 'https://a.example';
    await db.saveDraft(base, 'u', 'a.png', 'c1', '草稿一', updatedAt: 5);
    await db.saveDraft(base, 'u', 'a.png', 'c2', '草稿二');
    await db.saveDraft(base, 'u', 'b.png', 'c1', '别人的草稿');
    await db.saveDraft(base, 'v', 'a.png', 'c1', '另一个服务器');
    await db.saveDraft(base, 'w', 'a.png', 'c1', '另一个账号同聊天');
    final d1 = await db.loadDraft(base, 'u', 'a.png', 'c1');
    expect(d1?.text, '草稿一');
    expect(d1?.updatedAt, 5);
    expect((await db.loadDraft(base, 'u', 'a.png', 'c2'))?.text, '草稿二');
    expect((await db.loadDraft(base, 'u', 'b.png', 'c1'))?.text, '别人的草稿');
    expect((await db.loadDraft(base, 'v', 'a.png', 'c1'))?.text, '另一个服务器');
    expect((await db.loadDraft(base, 'w', 'a.png', 'c1'))?.text, '另一个账号同聊天');
    expect(await db.loadDraft(base, 'u', 'a.png', 'c3'), isNull);
    expect(await db.loadDraft('https://b.example', 'u', 'a.png', 'c1'), isNull);

    // 同一聊天再次保存是覆盖，不是第二条；只影响本账号。
    await db.saveDraft(base, 'u', 'a.png', 'c1', '改过');
    expect((await db.loadDraft(base, 'u', 'a.png', 'c1'))?.text, '改过');
    expect((await db.loadDraft(base, 'v', 'a.png', 'c1'))?.text, '另一个服务器');

    await db.deleteDraft(base, 'u', 'a.png', 'c1');
    expect(await db.loadDraft(base, 'u', 'a.png', 'c1'), isNull);
    expect((await db.loadDraft(base, 'u', 'a.png', 'c2'))?.text, '草稿二');
    expect((await db.loadDraft(base, 'v', 'a.png', 'c1'))?.text, '另一个服务器');

    await db.close();
    dir.deleteSync(recursive: true);
  });
}
