import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:st_protocol/st_protocol.dart';

import 'bookmarks.dart';
import 'reading_progress.dart';

class _SnapshotStale implements Exception {
  const _SnapshotStale();
}

/// 本地库（快照 / 消息 / 键值缓存 / 草稿 / 待定请求）。
///
/// v4 起所有缓存行都带已认证账号 `account`；v3 及更早升级上来的旧行
/// 标记为空串，永不自动归属给后来登录的账号。v5 增加按账号/聊天隔离的
/// `render_cache`，让最近打开过的聊天在重启后也能复用显示投影结果；
/// v6 增加按服务器 + 账号 + 角色 + 聊天隔离的 `reading_progress`；
/// v7 增加同作用域的本地 `floor_bookmarks`（只读跳转的原楼书签）。
class AppDb {
  AppDb._(this._db);

  final Database _db;

  static const int schemaVersion = 7;

  /// 持久渲染缓存只保留最近使用的聊天；其它聊天重新解析即可恢复。
  static const int renderCacheMaxChats = 20;
  static const int renderCacheMaxEntriesPerChat = 300;
  static const int renderCacheMaxBytesPerAccount = 8 * 1024 * 1024;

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
        await _ensureRenderCacheTable(db);
        await _ensureReadingProgressTable(db);
        await _ensureFloorBookmarksTable(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        // 旧结构迁移只针对 v3 及更早（或缺失待定请求表的半截旧库）。v4
        // 已经带有账号列，4→5 绝不能重跑这些重建，否则会把真实账号的
        // 快照/KV/草稿搬进空账号桶，造成已登录用户看到空数据或串号。
        if (oldVersion < 4) {
          if (oldVersion < 2 || !await _tableExists(db, 'pending_request')) {
            await _createPendingTableV4(db);
          } else {
            await _addColumnIfMissing(
              db,
              'pending_request',
              'account',
              "TEXT NOT NULL DEFAULT ''",
            );
            await _addColumnIfMissing(
              db,
              'pending_request',
              'ref_json',
              'TEXT',
            );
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
        } else if (!await _tableExists(db, 'pending_request')) {
          // v4 正常库必有待定请求表；若早期预览库缺表，只补建空表，不能
          // 触发下面会重建账号快照/草稿的旧版本迁移。
          await _createPendingTableV4(db);
        }
        if (newVersion >= 5) {
          await _ensureRenderCacheTable(db);
        }
        if (newVersion >= 6) {
          await _ensureReadingProgressTable(db);
        }
        if (newVersion >= 7) {
          await _ensureFloorBookmarksTable(db);
        }
      },
    );
    try {
      // 旧版本曾在 v1/v2 升级时只创建 draft_v4 却漏掉改名；库版本虽已是 4，
      // 仍需在打开后幂等修复，不能再次触发会清空账号归属的 v4 重建。
      await _ensureDraftTable(db);
      await _ensureReadingProgressTable(db);
      await _ensureFloorBookmarksTable(db);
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

  /// v5：按服务器 + 已认证账号 + 聊天 + 渲染请求 key 隔离的持久显示结果。
  /// `message` 原文/标签/正则/渲染器版本等都已折叠进 request_key；这里只保存
  /// 可重建的派生结果，不存凭据，也不参与写回服务器。
  static Future<void> _ensureRenderCacheTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS render_cache(
        base_url TEXT NOT NULL,
        account TEXT NOT NULL DEFAULT '',
        chat_key TEXT NOT NULL,
        request_key TEXT NOT NULL,
        kind TEXT NOT NULL,
        output TEXT NOT NULL,
        missing_body INTEGER NOT NULL DEFAULT 0,
        cache_key TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        hit_at INTEGER NOT NULL,
        PRIMARY KEY(base_url, account, chat_key, request_key)
      )''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_render_cache_chat '
      'ON render_cache(base_url, account, chat_key, hit_at)',
    );
  }

  /// v6：本地续读进度。仅派生数据，按规范化服务器 + 已认证账号 + 角色 +
  /// 聊天隔离；旧库升级只建空表，不把历史记录归给任何账号。
  static Future<void> _ensureReadingProgressTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS reading_progress(
        base_url TEXT NOT NULL,
        account TEXT NOT NULL DEFAULT '',
        avatar TEXT NOT NULL,
        chat TEXT NOT NULL,
        floor_index INTEGER NOT NULL,
        send_date TEXT NOT NULL DEFAULT '',
        is_user INTEGER NOT NULL DEFAULT 0,
        swipe_id INTEGER NOT NULL DEFAULT 0,
        content_version TEXT NOT NULL DEFAULT '',
        viewed_swipe INTEGER NOT NULL DEFAULT 0,
        viewed_content_version TEXT NOT NULL DEFAULT '',
        stable_identity INTEGER NOT NULL DEFAULT 0,
        anchor_fraction REAL NOT NULL DEFAULT 0,
        total_floors INTEGER NOT NULL DEFAULT 0,
        fetched_at INTEGER NOT NULL DEFAULT 0,
        saved_at INTEGER NOT NULL,
        PRIMARY KEY(base_url, account, avatar, chat)
      )''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_reading_progress_recent '
      'ON reading_progress(base_url, account, saved_at)',
    );
  }

  /// v7：本地楼层书签。按规范化服务器 + 已认证账号 + 角色 + 聊天隔离，
  /// 同一聊天的同一原楼只允许一条；升级只建空表，不把旧数据自动归属账号。
  static Future<void> _ensureFloorBookmarksTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS floor_bookmarks(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        base_url TEXT NOT NULL,
        account TEXT NOT NULL DEFAULT '',
        avatar TEXT NOT NULL,
        chat TEXT NOT NULL,
        floor_index INTEGER NOT NULL,
        send_date TEXT NOT NULL,
        is_user INTEGER NOT NULL DEFAULT 0,
        swipe_id INTEGER NOT NULL DEFAULT 0,
        content_version TEXT NOT NULL DEFAULT '',
        viewed_swipe INTEGER NOT NULL DEFAULT 0,
        viewed_content_version TEXT NOT NULL DEFAULT '',
        label TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        UNIQUE(base_url, account, avatar, chat, send_date, is_user)
      )''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_floor_bookmarks_scope '
      'ON floor_bookmarks(base_url, account, avatar, updated_at)',
    );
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

  /// 测试用：在快照写入事务开始前触发，生产环境保持 null。
  ///
  /// 用来确定性地放慢落盘窗口，验证版本推进时迟到快照不会污染本地缓存。
  Future<void> Function()? debugBeforeSnapshotCommit;

  Future<bool> saveSnapshot(
    String baseUrl,
    String account,
    String avatar,
    String chatFile,
    List<ChatMessage> messages, {
    bool Function()? stillCurrent,
  }) async {
    final hook = debugBeforeSnapshotCommit;
    if (hook != null) await hook();
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      return await _db.transaction<bool>((txn) async {
        // 进入事务时先检查一次；真正写入/提交前再检查一次，若版本已推进
        // 则抛出让 SQLite 回滚，旧快照不得覆盖已观察到的更新版本。
        if (stillCurrent != null && !stillCurrent()) return false;
        final rows = await txn.query(
          'snapshots',
          columns: ['id'],
          where:
              'base_url = ? AND account = ? AND avatar = ? AND chat_file = ?',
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
        if (stillCurrent != null && !stillCurrent()) {
          throw const _SnapshotStale();
        }
        return true;
      });
    } on _SnapshotStale {
      return false;
    }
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

  // ---- 渲染结果缓存（派生数据；按最近使用的聊天做有界清理） ----

  /// 批量写入/覆盖本聊天的渲染结果，并清理过期聊天、超额条目与字节预算。
  ///
  /// `now` 仅供测试注入确定性时间；生产路径使用当前毫秒时间戳。清理只在
  /// 同一服务器 + 账号内进行，绝不会跨账号淘汰或读取别的账号的缓存。
  Future<void> saveRenderCache(
    String baseUrl,
    String account,
    String chatKey,
    List<RenderCacheRow> rows, {
    int? now,
  }) async {
    if (rows.isEmpty) return;
    final timestamp = now ?? DateTime.now().millisecondsSinceEpoch;
    final unique = <String, RenderCacheRow>{
      for (final row in rows) row.requestKey: row,
    };
    await _db.transaction((txn) async {
      final insertBatch = txn.batch();
      for (final row in unique.values) {
        // 单条就超出账号预算的结果没有复用价值，直接不落盘。
        if (utf8.encode(row.output).length > renderCacheMaxBytesPerAccount) {
          continue;
        }
        insertBatch.insert('render_cache', {
          'base_url': baseUrl,
          'account': account,
          'chat_key': chatKey,
          'request_key': row.requestKey,
          'kind': row.kind,
          'output': row.output,
          'missing_body': row.missingBody ? 1 : 0,
          'cache_key': row.cacheKey,
          'created_at': timestamp,
          'hit_at': timestamp,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await insertBatch.commit(noResult: true);
      await txn.rawDelete(
        'DELETE FROM render_cache '
        'WHERE base_url = ? AND account = ? AND chat_key = ? AND rowid NOT IN ('
        '  SELECT rowid FROM render_cache '
        '  WHERE base_url = ? AND account = ? AND chat_key = ? '
        '  ORDER BY hit_at DESC, created_at DESC, rowid DESC LIMIT ?'
        ')',
        [
          baseUrl,
          account,
          chatKey,
          baseUrl,
          account,
          chatKey,
          renderCacheMaxEntriesPerChat,
        ],
      );
      await txn.rawDelete(
        'DELETE FROM render_cache '
        'WHERE base_url = ? AND account = ? AND chat_key NOT IN ('
        '  SELECT chat_key FROM render_cache '
        '  WHERE base_url = ? AND account = ? GROUP BY chat_key '
        '  ORDER BY MAX(hit_at) DESC, MAX(created_at) DESC LIMIT ?'
        ')',
        [baseUrl, account, baseUrl, account, renderCacheMaxChats],
      );
      // 最后再按账号总字节数裁剪最久未用的行；与聊天数量/条目数上限一起
      // 保证磁盘占用有界。SQLite 的 LENGTH(text) 是字符数，需按 UTF-8 字节
      // 计算，避免中文正文被低估约三倍。
      final sized = await txn.rawQuery(
        'SELECT rowid, LENGTH(CAST(output AS BLOB)) AS bytes '
        'FROM render_cache WHERE base_url = ? AND account = ? '
        'ORDER BY hit_at DESC, created_at DESC, rowid DESC',
        [baseUrl, account],
      );
      var used = 0;
      final remove = <int>[];
      for (final row in sized) {
        final bytes = row['bytes'] is int ? row['bytes']! as int : 0;
        if (used + bytes > renderCacheMaxBytesPerAccount) {
          final id = row['rowid'];
          if (id is int) remove.add(id);
        } else {
          used += bytes;
        }
      }
      if (remove.isNotEmpty) {
        final deleteBatch = txn.batch();
        for (final id in remove) {
          deleteBatch.delete(
            'render_cache',
            where: 'rowid = ?',
            whereArgs: [id],
          );
        }
        await deleteBatch.commit(noResult: true);
      }
    });
  }

  /// 读取某聊天的持久渲染结果（按最近使用排序）并刷新该聊天的 LRU 时间。
  Future<List<RenderCacheRow>> loadRenderCache(
    String baseUrl,
    String account,
    String chatKey, {
    int limit = 300,
    int? now,
  }) async {
    if (limit <= 0) return const [];
    final timestamp = now ?? DateTime.now().millisecondsSinceEpoch;
    return _db.transaction((txn) async {
      final rows = await txn.query(
        'render_cache',
        columns: ['request_key', 'kind', 'output', 'missing_body', 'cache_key'],
        where: 'base_url = ? AND account = ? AND chat_key = ?',
        whereArgs: [baseUrl, account, chatKey],
        orderBy: 'hit_at DESC, created_at DESC, rowid DESC',
        limit: limit,
      );
      if (rows.isNotEmpty) {
        await txn.update(
          'render_cache',
          {'hit_at': timestamp},
          where: 'base_url = ? AND account = ? AND chat_key = ?',
          whereArgs: [baseUrl, account, chatKey],
        );
      }
      final result = <RenderCacheRow>[];
      for (final row in rows) {
        final requestKey = row['request_key'];
        final kind = row['kind'];
        final output = row['output'];
        final cacheKey = row['cache_key'];
        if (requestKey is! String ||
            kind is! String ||
            output is! String ||
            cacheKey is! String) {
          // 损坏/被截断的派生缓存按未命中处理，不能影响阅读。
          continue;
        }
        result.add(
          RenderCacheRow(
            requestKey: requestKey,
            kind: kind,
            output: output,
            missingBody: (row['missing_body'] is int)
                ? (row['missing_body']! as int) != 0
                : false,
            cacheKey: cacheKey,
          ),
        );
      }
      return result;
    });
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

  // ---- v6：本地阅读进度（续读派生数据） ----

  Future<void> saveReadingProgress(ReadingProgress progress) async {
    final row = progress.toDbRow();
    // 写入键与读取/删除键保持同一规范化规则，避免 `.jsonl` 后缀产生
    // 同聊的两条记录或让最近阅读列表出现重复项。
    row['chat'] = normalizeChatName(row['chat'] as String);
    await _db.insert(
      'reading_progress',
      row,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<ReadingProgress?> loadReadingProgress(
    String baseUrl,
    String account,
    String avatar,
    String chat,
  ) async {
    final rows = await _db.query(
      'reading_progress',
      where: 'base_url = ? AND account = ? AND avatar = ? AND chat = ?',
      whereArgs: [baseUrl, account, avatar, chat],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return ReadingProgress.fromDbRow(rows.first);
  }

  /// 当前服务器 + 已认证账号最近读过的聊天（新的在前）。
  Future<List<ReadingProgress>> listReadingProgress(
    String baseUrl,
    String account, {
    int limit = 20,
  }) async {
    final rows = await _db.query(
      'reading_progress',
      where: 'base_url = ? AND account = ?',
      whereArgs: [baseUrl, account],
      orderBy: 'saved_at DESC',
      limit: limit,
    );
    return [for (final row in rows) ReadingProgress.fromDbRow(row)];
  }

  Future<void> deleteReadingProgress(
    String baseUrl,
    String account,
    String avatar,
    String chat,
  ) async {
    await _db.delete(
      'reading_progress',
      where: 'base_url = ? AND account = ? AND avatar = ? AND chat = ?',
      whereArgs: [baseUrl, account, avatar, chat],
    );
  }

  // ---- v7：本地楼层书签（只读跳转派生数据，写到本机库、不写服务器） ----

  /// 新增或更新同一原楼的书签：已有书签保留原 id/created_at，只更新
  /// 楼层位置、版本、名称与 updated_at，避免重复插入同一楼。
  Future<int> saveBookmark(FloorBookmark bookmark) async {
    final row = bookmark.toDbRow();
    row['chat'] = normalizeChatName(row['chat'] as String);
    row.remove('id');
    return _db.transaction((txn) async {
      final existing = await txn.query(
        'floor_bookmarks',
        columns: ['id', 'created_at'],
        where:
            'base_url = ? AND account = ? AND avatar = ? AND chat = ? '
            'AND send_date = ? AND is_user = ?',
        whereArgs: [
          row['base_url'],
          row['account'],
          row['avatar'],
          row['chat'],
          row['send_date'],
          row['is_user'],
        ],
        limit: 1,
      );
      if (existing.isEmpty) {
        return txn.insert('floor_bookmarks', row);
      }
      final id = existing.first['id']! as int;
      row['created_at'] = existing.first['created_at'] ?? row['created_at'];
      await txn.update(
        'floor_bookmarks',
        row,
        where: 'id = ?',
        whereArgs: [id],
      );
      return id;
    });
  }

  /// 按 id 读取当前服务器 + 账号的书签；其他账号/服务器不可见。
  Future<FloorBookmark?> loadBookmark(
    int id,
    String baseUrl,
    String account,
  ) async {
    final rows = await _db.query(
      'floor_bookmarks',
      where: 'id = ? AND base_url = ? AND account = ?',
      whereArgs: [id, baseUrl, account],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return FloorBookmark.fromDbRow(rows.first);
  }

  /// 当前服务器 + 账号的书签；[avatar] 非空时只取同一角色的不同聊天。
  Future<List<FloorBookmark>> listBookmarks(
    String baseUrl,
    String account, {
    String? avatar,
    int limit = 100,
  }) async {
    final rows = await _db.query(
      'floor_bookmarks',
      where: avatar == null
          ? 'base_url = ? AND account = ?'
          : 'base_url = ? AND account = ? AND avatar = ?',
      whereArgs: avatar == null
          ? [baseUrl, account]
          : [baseUrl, account, avatar],
      orderBy: 'updated_at DESC, id DESC',
      limit: limit,
    );
    return [for (final row in rows) FloorBookmark.fromDbRow(row)];
  }

  /// 只删除本作用域的书签；返回受影响行数。不会触碰服务器聊天/进度/草稿。
  Future<int> deleteBookmark(int id, String baseUrl, String account) =>
      _db.delete(
        'floor_bookmarks',
        where: 'id = ? AND base_url = ? AND account = ?',
        whereArgs: [id, baseUrl, account],
      );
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

/// 持久渲染缓存的一行原始数据；由仓库层转换为 `DisplayResult`。
class RenderCacheRow {
  const RenderCacheRow({
    required this.requestKey,
    required this.kind,
    required this.output,
    required this.missingBody,
    required this.cacheKey,
  });

  final String requestKey;
  final String kind;
  final String output;
  final bool missingBody;
  final String cacheKey;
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
