import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:st_protocol/st_protocol.dart';

/// 本地库（设计稿 §7 的 M1 子集：快照 / 消息 / 角色缓存 / 键值设置 / 草稿 + 待定请求）。
class AppDb {
  AppDb._(this._db);

  final Database _db;

  static Future<AppDb> open({String? path}) async {
    final dbPath =
        path ??
        p.join((await getApplicationSupportDirectory()).path, 'stgo.db');
    final db = await openDatabase(
      dbPath,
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
        await _createPendingTable(db);
        await _createDraftTable(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) await _createPendingTable(db);
        if (oldVersion < 3) await _createDraftTable(db);
      },
    );
    return AppDb._(db);
  }

  static Future<void> _createPendingTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS pending_request(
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
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_pending_chat '
      'ON pending_request(base_url, avatar, chat)',
    );
  }

  static Future<void> _createDraftTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS draft(
        base_url TEXT NOT NULL,
        avatar TEXT NOT NULL,
        chat TEXT NOT NULL,
        text TEXT NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY(base_url, avatar, chat)
      )''');
  }

  Future<void> close() => _db.close();

  /// 诊断用的纯计数：不含任何正文、凭据或账号。
  Future<AppDbStats> stats() async {
    Future<int> count(String table) async {
      final rows = await _db.rawQuery('SELECT COUNT(*) AS c FROM $table');
      return (rows.first['c'] as int?) ?? 0;
    }

    final pending = <String, int>{};
    final pendingRows = await _db.rawQuery(
      'SELECT state, COUNT(*) AS c FROM pending_request GROUP BY state',
    );
    for (final r in pendingRows) {
      final state = r['state'];
      if (state is String) pending[state] = (r['c'] as int?) ?? 0;
    }
    return AppDbStats(
      snapshots: await count('snapshots'),
      messages: await count('messages'),
      kv: await count('kv'),
      drafts: await count('draft'),
      pendingByState: Map.unmodifiable(pending),
    );
  }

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
        await txn.delete('messages', where: 'snapshot_id = ?', whereArgs: [id]);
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

  // ---- 待定请求（设计稿 §6.2 / §7，幂等与恢复） ----

  Future<void> savePending(String baseUrl, PendingRequest pending) async {
    await _db.insert('pending_request', {
      'request_id': pending.requestId,
      'base_url': baseUrl,
      'avatar': pending.target.avatar,
      'chat': pending.target.chat,
      'action': pending.action,
      'text': pending.text,
      'epoch': pending.epoch,
      'state': pending.state,
      'job_json': pending.job == null
          ? null
          : jsonEncode(pending.job!.toJson()),
      'error': pending.error,
      'created_at': pending.createdAt,
      'updated_at': pending.updatedAt,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<PendingRequest?> loadPending(String baseUrl, String requestId) async {
    final rows = await _db.query(
      'pending_request',
      where: 'base_url = ? AND request_id = ?',
      whereArgs: [baseUrl, requestId],
    );
    if (rows.isEmpty) return null;
    return _pendingFromRow(rows.first);
  }

  /// 某聊天最近的待定请求（新的在前）。
  Future<List<PendingRequest>> listPending(
    String baseUrl,
    String avatar,
    String chat,
  ) async {
    final rows = await _db.query(
      'pending_request',
      where: 'base_url = ? AND avatar = ? AND chat = ?',
      whereArgs: [baseUrl, avatar, chat],
      orderBy: 'created_at DESC',
    );
    return [for (final r in rows) _pendingFromRow(r)];
  }

  /// 某个服务器全部待定请求（新的在前），电脑页「待确认请求」用。
  Future<List<PendingRequest>> listPendingServer(
    String baseUrl, {
    int limit = 50,
  }) async {
    final rows = await _db.query(
      'pending_request',
      where: 'base_url = ?',
      whereArgs: [baseUrl],
      orderBy: 'created_at DESC',
      limit: limit,
    );
    return [for (final r in rows) _pendingFromRow(r)];
  }

  PendingRequest _pendingFromRow(Map<String, Object?> row) {
    RemoteJob? job;
    final jobJson = row['job_json'];
    if (jobJson is String) {
      try {
        final decoded = jsonDecode(jobJson);
        if (decoded is Map) {
          job = RemoteJob.fromJson(decoded.cast<String, Object?>());
        }
      } on Object {
        // job_json 损坏时当没有任务，保留请求本身。
      }
    }
    return PendingRequest(
      requestId: row['request_id']! as String,
      target: RemoteTarget(
        avatar: row['avatar']! as String,
        chat: row['chat']! as String,
      ),
      action: row['action']! as String,
      epoch: row['epoch']! as String,
      state: row['state']! as String,
      text: row['text']! as String,
      job: job,
      error: row['error'] is String ? row['error']! as String : '',
      createdAt: row['created_at']! as int,
      updatedAt: row['updated_at']! as int,
    );
  }

  // ---- 草稿（按 服务器/角色/聊天 隔离，退出不清；设计稿 §7） ----

  Future<void> saveDraft(
    String baseUrl,
    String avatar,
    String chat,
    String text, {
    int? updatedAt,
  }) async {
    await _db.insert('draft', {
      'base_url': baseUrl,
      'avatar': avatar,
      'chat': chat,
      'text': text,
      'updated_at': updatedAt ?? DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<({String text, int updatedAt})?> loadDraft(
    String baseUrl,
    String avatar,
    String chat,
  ) async {
    final rows = await _db.query(
      'draft',
      columns: ['text', 'updated_at'],
      where: 'base_url = ? AND avatar = ? AND chat = ?',
      whereArgs: [baseUrl, avatar, chat],
    );
    if (rows.isEmpty) return null;
    return (
      text: rows.first['text']! as String,
      updatedAt: rows.first['updated_at']! as int,
    );
  }

  Future<void> deleteDraft(String baseUrl, String avatar, String chat) async {
    await _db.delete(
      'draft',
      where: 'base_url = ? AND avatar = ? AND chat = ?',
      whereArgs: [baseUrl, avatar, chat],
    );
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

/// 本地库计数（诊断用）。
class AppDbStats {
  const AppDbStats({
    required this.snapshots,
    required this.messages,
    required this.kv,
    required this.drafts,
    required this.pendingByState,
  });

  final int snapshots;
  final int messages;
  final int kv;
  final int drafts;
  final Map<String, int> pendingByState;
}
