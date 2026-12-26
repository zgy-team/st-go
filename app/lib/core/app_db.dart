import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:st_protocol/st_protocol.dart';

/// 本地库（快照 / 消息 / 键值缓存 / 草稿 / 待定请求）。
///
/// v4 起所有缓存行都带已认证账号 `account`；v3 及更早升级上来的旧行
/// 标记为空串，永不自动归属给后来登录的账号。
class AppDb {
  AppDb._(this._db);

  final Database _db;

  static const int schemaVersion = 4;

  static Future<AppDb> open({String? path}) async {
    final dbPath =
        path ??
        p.join((await getApplicationSupportDirectory()).path, 'stgo.db');
    final db = await openDatabase(
      dbPath,
      version: schemaVersion,
      onCreate: (db, version) async {
        await _createSnapshotsV4(db);
        await db.execute('ALTER TABLE snapshots_v4 RENAME TO snapshots');
        await db.execute('''
          CREATE TABLE messages(
            snapshot_id INTEGER NOT NULL,
            idx INTEGER NOT NULL,
            payload TEXT NOT NULL,
            PRIMARY KEY(snapshot_id, idx)
          )''');
        await _createKvV4(db);
        await db.execute('ALTER TABLE kv_v4 RENAME TO kv');
        await _createPendingTableV4(db);
        await _createDraftTableV4(db);
        await db.execute('ALTER TABLE draft_v4 RENAME TO draft');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2 || !await _tableExists(db, 'pending_request')) {
          await _createPendingTableV4(db);
        } else {
          await _addColumnIfMissing(
            db,
            'pending_request',
            'account',
            "TEXT NOT NULL DEFAULT ''",
          );
          await _addColumnIfMissing(db, 'pending_request', 'ref_json', 'TEXT');
          await _addColumnIfMissing(
            db,
            'pending_request',
            'destination_json',
            'TEXT',
          );
          await _addColumnIfMissing(
            db,
            'pending_request',
            'server_version',
            "TEXT NOT NULL DEFAULT ''",
          );
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_pending_scope '
            'ON pending_request(base_url, account, avatar, chat)',
          );
        }
        if (oldVersion < 3) {
          // v2 还没有草稿表，直接建空的新表，不能从旧表搬运。
          await _ensureDraftTable(db);
        } else {
          await _rebuildDraftV4(db);
        }
        await db.execute('''
          CREATE TABLE IF NOT EXISTS messages(
            snapshot_id INTEGER NOT NULL,
            idx INTEGER NOT NULL,
            payload TEXT NOT NULL,
            PRIMARY KEY(snapshot_id, idx)
          )''');
        await _rebuildSnapshotsV4(db);
        await _rebuildKvV4(db);
      },
    );
    try {
      // 旧版本曾在 v1/v2 升级时只创建 draft_v4 却漏掉改名；库版本虽已是 4，
      // 仍需在打开后幂等修复，不能再次触发会清空账号归属的 v4 重建。
      await _ensureDraftTable(db);
    } on Object {
      await db.close();
      rethrow;
    }
    return AppDb._(db);
  }

  static Future<void> _addColumnIfMissing(
    Database db,
    String table,
    String column,
    String definition,
  ) async {
    final cols = await db.rawQuery('PRAGMA table_info($table)');
    final exists = cols.any((c) => c['name'] == column);
    if (!exists) {
      await db.execute('ALTER TABLE $table ADD COLUMN $column $definition');
    }
  }

  static Future<void> _createSnapshotsV4(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE snapshots_v4(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        base_url TEXT NOT NULL,
        account TEXT NOT NULL DEFAULT '',
        avatar TEXT NOT NULL,
        chat_file TEXT NOT NULL,
        fetched_at INTEGER NOT NULL,
        UNIQUE(base_url, account, avatar, chat_file)
      )''');
  }

  static Future<void> _createKvV4(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE kv_v4(
        key TEXT NOT NULL,
        account TEXT NOT NULL DEFAULT '',
        json TEXT NOT NULL,
        fetched_at INTEGER NOT NULL,
        PRIMARY KEY(key, account)
      )''');
  }

  static Future<void> _createPendingTableV4(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS pending_request(
        request_id TEXT PRIMARY KEY,
        base_url TEXT NOT NULL,
        account TEXT NOT NULL DEFAULT '',
        avatar TEXT NOT NULL,
        chat TEXT NOT NULL,
        action TEXT NOT NULL,
        text TEXT NOT NULL,
        epoch TEXT NOT NULL,
        state TEXT NOT NULL,
        job_json TEXT,
        error TEXT NOT NULL DEFAULT '',
        ref_json TEXT,
        destination_json TEXT,
        server_version TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_pending_scope '
      'ON pending_request(base_url, account, avatar, chat)',
    );
  }

  static Future<void> _createDraftTableV4(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS draft_v4(
        base_url TEXT NOT NULL,
        account TEXT NOT NULL DEFAULT '',
        avatar TEXT NOT NULL,
        chat TEXT NOT NULL,
        text TEXT NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY(base_url, account, avatar, chat)
      )''');
  }

  /// 保证最终表名是 `draft`：正常库不动；旧升级漏掉改名的库原地改名；
  /// 两张表都没有时建一张空表。修复不重置任何账号字段。
  static Future<void> _ensureDraftTable(Database db) async {
    if (await _tableExists(db, 'draft')) return;
    if (await _tableExists(db, 'draft_v4')) {
      await db.execute('ALTER TABLE draft_v4 RENAME TO draft');
      return;
    }
    await _createDraftTableV4(db);
    await db.execute('ALTER TABLE draft_v4 RENAME TO draft');
  }

  static Future<bool> _tableExists(Database db, String table) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
      [table],
    );
    return rows.isNotEmpty;
  }

  static Future<void> _rebuildSnapshotsV4(Database db) async {
    await _createSnapshotsV4(db);
    if (await _tableExists(db, 'snapshots')) {
      // 旧库的账号归属不明，统一落到空账号；真实账号查询看不到它们。
      await db.execute('''
        INSERT INTO snapshots_v4(id, base_url, account, avatar, chat_file, fetched_at)
        SELECT id, base_url, '', avatar, chat_file, fetched_at FROM snapshots
      ''');
      await db.execute('DROP TABLE snapshots');
    }
    await db.execute('ALTER TABLE snapshots_v4 RENAME TO snapshots');
  }

  static Future<void> _rebuildKvV4(Database db) async {
    await _createKvV4(db);
    if (await _tableExists(db, 'kv')) {
      await db.execute('''
        INSERT INTO kv_v4(key, account, json, fetched_at)
        SELECT key, '', json, fetched_at FROM kv
      ''');
      await db.execute('DROP TABLE kv');
    }
    await db.execute('ALTER TABLE kv_v4 RENAME TO kv');
  }

  static Future<void> _rebuildDraftV4(Database db) async {
    await _createDraftTableV4(db);
    await db.execute('''
      INSERT INTO draft_v4(base_url, account, avatar, chat, text, updated_at)
      SELECT base_url, '', avatar, chat, text, updated_at FROM draft
    ''');
    await db.execute('DROP TABLE draft');
    await db.execute('ALTER TABLE draft_v4 RENAME TO draft');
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

  // ---- 快照 / 消息（baseUrl + account + avatar + chatFile） ----

  Future<void> saveSnapshot(
    String baseUrl,
    String account,
    String avatar,
    String chatFile,
    List<ChatMessage> messages,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.transaction((txn) async {
      final rows = await txn.query(
        'snapshots',
        columns: ['id'],
        where: 'base_url = ? AND account = ? AND avatar = ? AND chat_file = ?',
        whereArgs: [baseUrl, account, avatar, chatFile],
      );
      int id;
      Map<int, String> previous = const {};
      if (rows.isEmpty) {
        id = await txn.insert('snapshots', {
          'base_url': baseUrl,
          'account': account,
          'avatar': avatar,
          'chat_file': chatFile,
          'fetched_at': now,
        });
      } else {
        id = rows.first['id']! as int;
        final oldRows = await txn.query(
          'messages',
          columns: ['idx', 'payload'],
          where: 'snapshot_id = ?',
          whereArgs: [id],
        );
        previous = {
          for (final r in oldRows)
            if (r['idx'] is int && r['payload'] is String)
              r['idx']! as int: r['payload']! as String,
        };
        await txn.update(
          'snapshots',
          {'fetched_at': now},
          where: 'id = ?',
          whereArgs: [id],
        );
      }
      final batch = txn.batch();
      final nextIndexes = <int>{};
      for (final m in messages) {
        final payload = jsonEncode(m.raw);
        nextIndexes.add(m.index);
        if (previous[m.index] == payload) continue;
        batch.insert('messages', {
          'snapshot_id': id,
          'idx': m.index,
          'payload': payload,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      // 删除已不存在的旧楼层（idx 由 parseSnapshot 保证连续；仍按集合兜底）。
      for (final idx in previous.keys) {
        if (!nextIndexes.contains(idx)) {
          batch.delete(
            'messages',
            where: 'snapshot_id = ? AND idx = ?',
            whereArgs: [id, idx],
          );
        }
      }
      await batch.commit(noResult: true);
    });
  }

  Future<({List<ChatMessage> messages, int fetchedAt})?> loadSnapshot(
    String baseUrl,
    String account,
    String avatar,
    String chatFile,
  ) async {
    final rows = await _db.query(
      'snapshots',
      columns: ['id', 'fetched_at'],
      where: 'base_url = ? AND account = ? AND avatar = ? AND chat_file = ?',
      whereArgs: [baseUrl, account, avatar, chatFile],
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
    final messages = _decodeMessageRows(msgRows);
    return (messages: messages, fetchedAt: fetchedAt);
  }

  /// 读取聊天快照的一页（keyset 分页）。
  ///
  /// `beforeIndex` 为空时返回最新的一页；传入上一页的 `oldestIndex` 则返回
  /// 更早的一页。结果始终按 `idx` 升序，查询走 `messages(snapshot_id, idx)`
  /// 复合主键索引，不会把整本聊天一次读进内存。[MessageWindow.hasMore]
  /// 表示窗口之前仍有更早楼层。
  Future<MessageWindow?> loadSnapshotWindow(
    String baseUrl,
    String account,
    String avatar,
    String chatFile, {
    int? beforeIndex,
    int limit = 80,
  }) async {
    if (limit <= 0) {
      throw ArgumentError.value(limit, 'limit', 'must be > 0');
    }
    return _db.transaction((txn) async {
      final rows = await txn.query(
        'snapshots',
        columns: ['id', 'fetched_at'],
        where: 'base_url = ? AND account = ? AND avatar = ? AND chat_file = ?',
        whereArgs: [baseUrl, account, avatar, chatFile],
      );
      if (rows.isEmpty) return null;
      final id = rows.first['id']! as int;
      final fetchedAt = rows.first['fetched_at']! as int;
      final msgRows = await txn.query(
        'messages',
        columns: ['idx', 'payload'],
        where: beforeIndex == null
            ? 'snapshot_id = ?'
            : 'snapshot_id = ? AND idx < ?',
        whereArgs: beforeIndex == null ? [id] : [id, beforeIndex],
        orderBy: 'idx DESC',
        limit: limit + 1,
      );
      final hasMore = msgRows.length > limit;
      final page = hasMore ? msgRows.sublist(0, limit) : msgRows;
      final messages = _decodeMessageRows(page.reversed);
      final countRows = await txn.rawQuery(
        'SELECT COUNT(*) AS c FROM messages WHERE snapshot_id = ?',
        [id],
      );
      final totalCount = (countRows.first['c'] as int?) ?? 0;
      return MessageWindow(
        messages: messages,
        fetchedAt: fetchedAt,
        hasMore: hasMore,
        oldestIndex: messages.isEmpty ? null : messages.first.index,
        totalCount: totalCount,
      );
    });
  }

  List<ChatMessage> _decodeMessageRows(Iterable<Map<String, Object?>> rows) {
    final messages = <ChatMessage>[];
    for (final r in rows) {
      final payload = r['payload'];
      final idx = r['idx'];
      if (idx is! int) continue;
      if (payload is! String) {
        messages.add(_corruptedMessagePlaceholder(idx));
        continue;
      }
      try {
        final raw = jsonDecode(payload);
        if (raw is! Map) {
          messages.add(_corruptedMessagePlaceholder(idx));
          continue;
        }
        messages.add(
          ChatMessage.fromJson(raw.cast<String, Object?>(), index: idx),
        );
      } on Object {
        messages.add(_corruptedMessagePlaceholder(idx));
      }
    }
    return messages;
  }

  /// 损坏行仍占住原楼层下标：否则后面的真实楼层整体错位，阅读器会把它们
  /// 全部当成窗口外而显示空白。占位行不携带原始 payload，`floorRef` 因而
  /// 拒绝生成任何编辑/删除/重 roll 引用；下一次正常快照会覆盖坏行。
  ChatMessage _corruptedMessagePlaceholder(int index) => ChatMessage(
    index: index,
    name: '本地缓存',
    isUser: false,
    sendDate: '',
    mes: '这一楼的本地缓存已损坏，暂时无法显示。刷新同步后可恢复。',
    swipeId: 0,
    isSystem: true,
    extraType: '',
    raw: const <String, Object?>{},
  );

  // ---- 待定请求（设计稿 §6.2 / §7，幂等与恢复） ----

  Future<void> savePending(
    String baseUrl,
    String account,
    PendingRequest pending,
  ) async {
    await _db.insert('pending_request', {
      'request_id': pending.requestId,
      'base_url': baseUrl,
      'account': account,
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
      'ref_json': pending.ref == null
          ? null
          : jsonEncode(pending.ref!.toJson()),
      'destination_json': pending.destination == null
          ? null
          : jsonEncode(pending.destination!.toJson()),
      'server_version': pending.serverVersion,
      'created_at': pending.createdAt,
      'updated_at': pending.updatedAt,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<PendingRequest?> loadPending(
    String baseUrl,
    String account,
    String requestId,
  ) async {
    final rows = await _db.query(
      'pending_request',
      where: 'base_url = ? AND account = ? AND request_id = ?',
      whereArgs: [baseUrl, account, requestId],
    );
    if (rows.isEmpty) return null;
    return _pendingFromRow(rows.first, account);
  }

  /// 某聊天最近的待定请求（新的在前）。
  Future<List<PendingRequest>> listPending(
    String baseUrl,
    String account,
    String avatar,
    String chat,
  ) async {
    final rows = await _db.query(
      'pending_request',
      where: 'base_url = ? AND account = ? AND avatar = ? AND chat = ?',
      whereArgs: [baseUrl, account, avatar, chat],
      orderBy: 'created_at DESC',
    );
    return [for (final r in rows) _pendingFromRow(r, account)];
  }

  /// 某服务器（当前账号）全部待定请求（新的在前），电脑页「待确认请求」用。
  Future<List<PendingRequest>> listPendingServer(
    String baseUrl,
    String account, {
    int limit = 50,
  }) async {
    final rows = await _db.query(
      'pending_request',
      where: 'base_url = ? AND account = ?',
      whereArgs: [baseUrl, account],
      orderBy: 'created_at DESC',
      limit: limit,
    );
    return [for (final r in rows) _pendingFromRow(r, account)];
  }

  PendingRequest _pendingFromRow(Map<String, Object?> row, String account) {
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
    FloorRef? ref;
    final refJson = row['ref_json'];
    if (refJson is String) {
      try {
        final decoded = jsonDecode(refJson);
        if (decoded is Map) {
          ref = FloorRef.fromJson(decoded.cast<String, Object?>());
        }
      } on Object {
        // ref_json 损坏时保留请求，执行前会因缺少版本依据被拒绝。
      }
    }
    RemoteTarget? destination;
    final destJson = row['destination_json'];
    if (destJson is String) {
      try {
        final decoded = jsonDecode(destJson);
        if (decoded is Map) {
          destination = RemoteTarget.fromJson(decoded.cast<String, Object?>());
        }
      } on Object {
        // 目标损坏时保留请求，由人工核对。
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
      ref: ref,
      destination: destination,
      account: row['account'] is String ? row['account']! as String : account,
      serverVersion: row['server_version'] is String
          ? row['server_version']! as String
          : '',
      createdAt: row['created_at']! as int,
      updatedAt: row['updated_at']! as int,
    );
  }

  // ---- 草稿（按 服务器+账号+角色+聊天 隔离，退出不清；设计稿 §7） ----

  Future<void> saveDraft(
    String baseUrl,
    String account,
    String avatar,
    String chat,
    String text, {
    int? updatedAt,
  }) async {
    await _db.insert('draft', {
      'base_url': baseUrl,
      'account': account,
      'avatar': avatar,
      'chat': chat,
      'text': text,
      'updated_at': updatedAt ?? DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<({String text, int updatedAt})?> loadDraft(
    String baseUrl,
    String account,
    String avatar,
    String chat,
  ) async {
    final rows = await _db.query(
      'draft',
      columns: ['text', 'updated_at'],
      where: 'base_url = ? AND account = ? AND avatar = ? AND chat = ?',
      whereArgs: [baseUrl, account, avatar, chat],
    );
    if (rows.isEmpty) return null;
    return (
      text: rows.first['text']! as String,
      updatedAt: rows.first['updated_at']! as int,
    );
  }

  Future<void> deleteDraft(
    String baseUrl,
    String account,
    String avatar,
    String chat,
  ) async {
    await _db.delete(
      'draft',
      where: 'base_url = ? AND account = ? AND avatar = ? AND chat = ?',
      whereArgs: [baseUrl, account, avatar, chat],
    );
  }

  // ---- 键值缓存（角色列表 / 设置） ----

  Future<void> saveKv(String key, Object? value, {String account = ''}) async {
    await _db.insert('kv', {
      'key': key,
      'account': account,
      'json': jsonEncode(value),
      'fetched_at': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<({Object? value, int fetchedAt})?> loadKv(
    String key, {
    String account = '',
  }) async {
    final rows = await _db.query(
      'kv',
      columns: ['json', 'fetched_at'],
      where: 'key = ? AND account = ?',
      whereArgs: [key, account],
    );
    if (rows.isEmpty) return null;
    final rawJson = rows.first['json'];
    if (rawJson is! String) return null;
    final Object? value;
    try {
      value = jsonDecode(rawJson);
    } on FormatException {
      // 旧版本/异常退出可能留下截断或非法的 JSON；KV 只是可恢复缓存，
      // 损坏行按未命中处理，避免主题读取或离线回退把整个入口拖垮。
      return null;
    }
    return (value: value, fetchedAt: rows.first['fetched_at']! as int);
  }

  /// 删除一个键值缓存；用于清除「角色级覆盖」这类需要回落到默认值的偏好。
  Future<void> deleteKv(String key, {String account = ''}) async {
    await _db.delete(
      'kv',
      where: 'key = ? AND account = ?',
      whereArgs: [key, account],
    );
  }
}

/// 聊天快照的一页消息：按楼层下标升序，附带 `hasMore` 与最早下标供继续翻页。
class MessageWindow {
  const MessageWindow({
    required this.messages,
    required this.fetchedAt,
    required this.hasMore,
    required this.oldestIndex,
    required this.totalCount,
  });

  final List<ChatMessage> messages;
  final int fetchedAt;
  final bool hasMore;

  /// 本页最早楼层下标；空页时为 null，可直接作为下一次 `beforeIndex`。
  final int? oldestIndex;

  /// 同一快照内的楼层总数，用于窗口化列表的虚拟下标空间。
  final int totalCount;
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
