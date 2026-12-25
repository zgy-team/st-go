import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:st_protocol/st_protocol.dart';

/// 本地库（设计稿 §7 的 M1 子集：快照 / 消息 / 角色缓存 / 键值设置）。
class AppDb {
  AppDb._(this._db);

  final Database _db;

  static Future<AppDb> open({String? path}) async {
    final dbPath =
        path ?? p.join((await getApplicationSupportDirectory()).path, 'stgo.db');
    final db = await openDatabase(
      dbPath,
      version: 1,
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
      },
    );
    return AppDb._(db);
  }

  Future<void> close() => _db.close();

  // ---- 快照 / 消息 ----

  Future<void> saveSnapshot(
    String baseUrl,
    String avatar,
    String chatFile,
    List<ChatMessage> messages,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.transaction((txn) async {
      final rows = await txn.query(
        'snapshots',
        columns: ['id'],
        where: 'base_url = ? AND avatar = ? AND chat_file = ?',
        whereArgs: [baseUrl, avatar, chatFile],
      );
      int id;
      if (rows.isEmpty) {
        id = await txn.insert('snapshots', {
          'base_url': baseUrl,
          'avatar': avatar,
          'chat_file': chatFile,
          'fetched_at': now,
        });
      } else {
        id = rows.first['id']! as int;
        await txn.delete(
          'messages',
          where: 'snapshot_id = ?',
          whereArgs: [id],
        );
        await txn.update(
          'snapshots',
          {'fetched_at': now},
          where: 'id = ?',
          whereArgs: [id],
        );
      }
      final batch = txn.batch();
      for (final m in messages) {
        batch.insert('messages', {
          'snapshot_id': id,
          'idx': m.index,
          'payload': jsonEncode(m.raw),
        });
      }
      await batch.commit(noResult: true);
    });
  }

  Future<({List<ChatMessage> messages, int fetchedAt})?> loadSnapshot(
    String baseUrl,
    String avatar,
    String chatFile,
  ) async {
    final rows = await _db.query(
      'snapshots',
      columns: ['id', 'fetched_at'],
      where: 'base_url = ? AND avatar = ? AND chat_file = ?',
      whereArgs: [baseUrl, avatar, chatFile],
    );
    if (rows.isEmpty) return null;
    final id = rows.first['id']! as int;
    final fetchedAt = rows.first['fetched_at']! as int;
    final msgRows = await _db.query(
      'messages',
      columns: ['idx', 'payload'],
      where: 'snapshot_id = ?',
      whereArgs: [id],
      orderBy: 'idx ASC',
    );
    final messages = <ChatMessage>[];
    for (final r in msgRows) {
      final payload = r['payload'];
      final idx = r['idx'];
      if (payload is! String || idx is! int) continue;
      try {
        final raw = jsonDecode(payload);
        if (raw is Map) {
          messages.add(
            ChatMessage.fromJson(raw.cast<String, Object?>(), index: idx),
          );
        }
      } on Object {
        // 跳过损坏的行，别让一行坏数据拖垮整本阅读。
      }
    }
    return (messages: messages, fetchedAt: fetchedAt);
  }

  // ---- 键值缓存（角色列表 / 设置） ----

  Future<void> saveKv(String key, Object? value) async {
    await _db.insert('kv', {
      'key': key,
      'json': jsonEncode(value),
      'fetched_at': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<({Object? value, int fetchedAt})?> loadKv(String key) async {
    final rows = await _db.query(
      'kv',
      columns: ['json', 'fetched_at'],
      where: 'key = ?',
      whereArgs: [key],
    );
    if (rows.isEmpty) return null;
    return (
      value: jsonDecode(rows.first['json']! as String),
      fetchedAt: rows.first['fetched_at']! as int,
    );
  }
}
