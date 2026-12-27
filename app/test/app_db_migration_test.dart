import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/bookmarks.dart';
import 'package:st_go/core/reading_progress.dart';
import 'package:st_protocol/st_protocol.dart';

const _base = 'https://chat.example';
const _avatar = 'alice.png';
const _chat = 'chat1';

Future<String> _newPath(String name) async {
  final dir = await Directory.systemTemp.createTemp('stgo_migrate_${name}_');
  addTearDown(() async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // 旧代码失败路径可能未走到 close，FFI isolate 退出后系统回收临时目录。
    }
  });
  return p.join(dir.path, 'legacy.db');
}

Future<void> _createDb(
  String path,
  int version,
  Future<void> Function(Database db) seed,
) async {
  final db = await databaseFactory.openDatabase(
    path,
    options: OpenDatabaseOptions(
      version: version,
      onCreate: (db, _) => seed(db),
    ),
  );
  await db.close();
}

Future<void> _createSnapshotTables(Database db, {required bool v4}) async {
  await db.execute('''
    CREATE TABLE snapshots(
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      base_url TEXT NOT NULL,
      ${v4 ? "account TEXT NOT NULL DEFAULT ''," : ''}
      avatar TEXT NOT NULL,
      chat_file TEXT NOT NULL,
      fetched_at INTEGER NOT NULL,
      UNIQUE(base_url, ${v4 ? 'account, ' : ''}avatar, chat_file)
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
      key TEXT NOT NULL,
      ${v4 ? "account TEXT NOT NULL DEFAULT ''," : ''}
      json TEXT NOT NULL,
      fetched_at INTEGER NOT NULL,
      PRIMARY KEY(key${v4 ? ', account' : ''})
    )''');
}

Future<void> _seedLegacyData(Database db) async {
  final sid = await db.insert('snapshots', {
    'base_url': _base,
    'avatar': _avatar,
    'chat_file': _chat,
    'fetched_at': 10,
  });
  await db.insert('messages', {
    'snapshot_id': sid,
    'idx': 0,
    'payload': jsonEncode({
      'name': 'Old',
      'is_user': false,
      'send_date': 'd',
      'mes': '旧聊天内容',
      'swipe_id': 0,
    }),
  });
  await db.insert('kv', {
    'key': 'legacy-key',
    'json': jsonEncode('旧缓存'),
    'fetched_at': 10,
  });
}

Future<void> _createLegacyPending(Database db) async {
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
  await db.insert('pending_request', {
    'request_id': 'legacyreq',
    'base_url': _base,
    'avatar': _avatar,
    'chat': _chat,
    'action': 'send',
    'text': '旧请求',
    'epoch': 'ep',
    'state': 'queued',
    'job_json': null,
    'error': '',
    'created_at': 1,
    'updated_at': 2,
  });
}

Future<Set<String>> _tableNames(String path) async {
  final raw = await databaseFactory.openDatabase(path);
  try {
    final rows = await raw.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table'",
    );
    final version =
        (await raw.rawQuery('PRAGMA user_version')).first.values.first as int;
    expect(version, AppDb.schemaVersion);
    return rows.map((r) => r['name']! as String).toSet();
  } finally {
    await raw.close();
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('v1 旧库升级后草稿表可用，旧快照/KV 仍隔离在空账号桶', () async {
    final path = await _newPath('v1');
    await _createDb(path, 1, (db) async {
      await _createSnapshotTables(db, v4: false);
      await _seedLegacyData(db);
    });

    final db = await AppDb.open(path: path);
    await db.saveDraft(_base, 'u', _avatar, _chat, 'v1 新草稿');
    expect((await db.loadDraft(_base, 'u', _avatar, _chat))?.text, 'v1 新草稿');
    expect(await db.loadDraft(_base, '', _avatar, _chat), isNull);
    expect(await db.loadKv('legacy-key', account: 'u'), isNull);
    expect((await db.loadKv('legacy-key', account: ''))?.value, '旧缓存');
    expect(await db.loadSnapshot(_base, 'u', _avatar, _chat), isNull);
    expect(
      (await db.loadSnapshot(
        _base,
        '',
        _avatar,
        _chat,
      ))?.messages.single.raw['mes'],
      '旧聊天内容',
    );
    expect((await db.stats()).drafts, 1);
    await db.close();

    final tables = await _tableNames(path);
    expect(tables, contains('draft'));
    expect(tables, isNot(contains('draft_v4')));

    final reopened = await AppDb.open(path: path);
    expect(
      (await reopened.loadDraft(_base, 'u', _avatar, _chat))?.text,
      'v1 新草稿',
    );
    await reopened.saveDraft(_base, 'u', _avatar, _chat, 'v1 重开后可写');
    expect(
      (await reopened.loadDraft(_base, 'u', _avatar, _chat))?.text,
      'v1 重开后可写',
    );
    await reopened.close();
  });

  test('v2 旧库升级后草稿表可用，旧待定请求迁入空账号隔离区', () async {
    final path = await _newPath('v2');
    await _createDb(path, 2, (db) async {
      await _createSnapshotTables(db, v4: false);
      await _createLegacyPending(db);
      await _seedLegacyData(db);
    });

    final db = await AppDb.open(path: path);
    await db.saveDraft(_base, 'u', _avatar, _chat, 'v2 新草稿');
    expect((await db.loadDraft(_base, 'u', _avatar, _chat))?.text, 'v2 新草稿');
    final legacy = await db.loadPending(_base, '', 'legacyreq');
    expect(legacy?.text, '旧请求');
    expect(await db.loadPending(_base, 'u', 'legacyreq'), isNull);
    expect((await db.loadKv('legacy-key', account: ''))?.value, '旧缓存');
    expect(await db.loadKv('legacy-key', account: 'u'), isNull);
    expect(await db.loadSnapshot(_base, 'u', _avatar, _chat), isNull);
    await db.close();

    final tables = await _tableNames(path);
    expect(tables, contains('draft'));
    expect(tables, isNot(contains('draft_v4')));
    final raw = await databaseFactory.openDatabase(path);
    try {
      final pendingCols = await raw.rawQuery(
        'PRAGMA table_info(pending_request)',
      );
      expect(
        pendingCols.map((c) => c['name']),
        containsAll([
          'account',
          'ref_json',
          'destination_json',
          'server_version',
        ]),
      );
      final draftCols = await raw.rawQuery('PRAGMA table_info(draft)');
      expect(draftCols.map((c) => c['name']), contains('account'));
    } finally {
      await raw.close();
    }
  });

  test('旧版本已在 v4 打开且只剩 draft_v4 时，打开自动修复并保留账号数据', () async {
    final path = await _newPath('broken_v4');
    await _createDb(path, 4, (db) async {
      await _createSnapshotTables(db, v4: true);
      await db.execute('''
        CREATE TABLE pending_request(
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
      await db.execute('''
        CREATE TABLE draft_v4(
          base_url TEXT NOT NULL,
          account TEXT NOT NULL DEFAULT '',
          avatar TEXT NOT NULL,
          chat TEXT NOT NULL,
          text TEXT NOT NULL,
          updated_at INTEGER NOT NULL,
          PRIMARY KEY(base_url, account, avatar, chat)
        )''');
      final sid = await db.insert('snapshots', {
        'base_url': _base,
        'account': 'alice',
        'avatar': _avatar,
        'chat_file': _chat,
        'fetched_at': 10,
      });
      await db.insert('messages', {
        'snapshot_id': sid,
        'idx': 0,
        'payload': jsonEncode({
          'name': 'Alice',
          'is_user': false,
          'send_date': 'd',
          'mes': 'alice 的聊天',
          'swipe_id': 0,
        }),
      });
      await db.insert('kv', {
        'key': 'alice-key',
        'account': 'alice',
        'json': jsonEncode('alice 缓存'),
        'fetched_at': 10,
      });
      await db.insert('pending_request', {
        'request_id': 'alice-req',
        'base_url': _base,
        'account': 'alice',
        'avatar': _avatar,
        'chat': _chat,
        'action': 'send',
        'text': 'alice 请求',
        'epoch': 'ep',
        'state': 'queued',
        'error': '',
        'server_version': '',
        'created_at': 1,
        'updated_at': 2,
      });
      await db.insert('draft_v4', {
        'base_url': _base,
        'account': 'alice',
        'avatar': _avatar,
        'chat': _chat,
        'text': 'alice 旧草稿',
        'updated_at': 1,
      });
    });

    final db = await AppDb.open(path: path);
    expect(
      (await db.loadDraft(_base, 'alice', _avatar, _chat))?.text,
      'alice 旧草稿',
    );
    expect(await db.loadDraft(_base, 'u', _avatar, _chat), isNull);
    expect(await db.loadDraft(_base, '', _avatar, _chat), isNull);
    expect(
      (await db.loadSnapshot(
        _base,
        'alice',
        _avatar,
        _chat,
      ))?.messages.single.raw['mes'],
      'alice 的聊天',
    );
    expect((await db.loadKv('alice-key', account: 'alice'))?.value, 'alice 缓存');
    expect(await db.loadKv('alice-key', account: ''), isNull);
    expect(
      (await db.loadPending(_base, 'alice', 'alice-req'))?.text,
      'alice 请求',
    );
    await db.saveDraft(_base, 'alice', _avatar, _chat, '修复后可写');
    expect((await db.loadDraft(_base, 'alice', _avatar, _chat))?.text, '修复后可写');
    await db.close();

    final tables = await _tableNames(path);
    expect(tables, contains('draft'));
    expect(tables, isNot(contains('draft_v4')));
  });

  test('健康 v4 打开保持账号快照/KV/草稿/待定请求不变', () async {
    final path = await _newPath('healthy_v4');
    await _createDb(path, 4, (db) async {
      await _createSnapshotTables(db, v4: true);
      await db.execute('''
        CREATE TABLE pending_request(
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
      await db.execute('''
        CREATE TABLE draft(
          base_url TEXT NOT NULL,
          account TEXT NOT NULL DEFAULT '',
          avatar TEXT NOT NULL,
          chat TEXT NOT NULL,
          text TEXT NOT NULL,
          updated_at INTEGER NOT NULL,
          PRIMARY KEY(base_url, account, avatar, chat)
        )''');
      final sid = await db.insert('snapshots', {
        'base_url': _base,
        'account': 'alice',
        'avatar': _avatar,
        'chat_file': _chat,
        'fetched_at': 10,
      });
      await db.insert('messages', {
        'snapshot_id': sid,
        'idx': 0,
        'payload': jsonEncode({
          'name': 'Alice',
          'is_user': false,
          'send_date': 'd',
          'mes': 'alice 的聊天',
          'swipe_id': 0,
        }),
      });
      await db.insert('kv', {
        'key': 'alice-key',
        'account': 'alice',
        'json': jsonEncode('alice 缓存'),
        'fetched_at': 10,
      });
      await db.insert('pending_request', {
        'request_id': 'alice-req',
        'base_url': _base,
        'account': 'alice',
        'avatar': _avatar,
        'chat': _chat,
        'action': 'send',
        'text': 'alice 请求',
        'epoch': 'ep',
        'state': 'queued',
        'error': '',
        'server_version': '',
        'created_at': 1,
        'updated_at': 2,
      });
      await db.insert('draft', {
        'base_url': _base,
        'account': 'alice',
        'avatar': _avatar,
        'chat': _chat,
        'text': 'alice 草稿',
        'updated_at': 1,
      });
    });

    final db = await AppDb.open(path: path);
    expect(
      (await db.loadDraft(_base, 'alice', _avatar, _chat))?.text,
      'alice 草稿',
    );
    expect(await db.loadDraft(_base, '', _avatar, _chat), isNull);
    expect(
      (await db.loadSnapshot(
        _base,
        'alice',
        _avatar,
        _chat,
      ))?.messages.single.raw['mes'],
      'alice 的聊天',
    );
    expect((await db.loadKv('alice-key', account: 'alice'))?.value, 'alice 缓存');
    expect(await db.loadKv('alice-key', account: ''), isNull);
    expect(
      (await db.loadPending(_base, 'alice', 'alice-req'))?.text,
      'alice 请求',
    );
    expect(await db.loadPending(_base, '', 'alice-req'), isNull);
    await db.close();
  });

  test('v4→v5 升级保留账号数据并只新增 render_cache，不重跑账号重建', () async {
    final path = await _newPath('v4_to_v5');
    await _createDb(path, 4, (db) async {
      await _createSnapshotTables(db, v4: true);
      await db.execute('''
        CREATE TABLE pending_request(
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
      await db.execute('''
        CREATE TABLE draft(
          base_url TEXT NOT NULL,
          account TEXT NOT NULL DEFAULT '',
          avatar TEXT NOT NULL,
          chat TEXT NOT NULL,
          text TEXT NOT NULL,
          updated_at INTEGER NOT NULL,
          PRIMARY KEY(base_url, account, avatar, chat)
        )''');
      final sid = await db.insert('snapshots', {
        'base_url': _base,
        'account': 'alice',
        'avatar': _avatar,
        'chat_file': _chat,
        'fetched_at': 10,
      });
      await db.insert('messages', {
        'snapshot_id': sid,
        'idx': 0,
        'payload': jsonEncode({
          'name': 'Alice',
          'is_user': false,
          'send_date': 'd',
          'mes': '升级前 alice 的聊天',
          'swipe_id': 0,
        }),
      });
      await db.insert('kv', {
        'key': 'alice-key',
        'account': 'alice',
        'json': jsonEncode('升级前 alice 缓存'),
        'fetched_at': 10,
      });
      await db.insert('pending_request', {
        'request_id': 'alice-req',
        'base_url': _base,
        'account': 'alice',
        'avatar': _avatar,
        'chat': _chat,
        'action': 'send',
        'text': '升级前 alice 请求',
        'epoch': 'ep',
        'state': 'queued',
        'error': '',
        'server_version': '',
        'created_at': 1,
        'updated_at': 2,
      });
      await db.insert('draft', {
        'base_url': _base,
        'account': 'alice',
        'avatar': _avatar,
        'chat': _chat,
        'text': '升级前 alice 草稿',
        'updated_at': 1,
      });
    });

    final db = await AppDb.open(path: path);
    expect(
      (await db.loadDraft(_base, 'alice', _avatar, _chat))?.text,
      '升级前 alice 草稿',
    );
    expect(await db.loadDraft(_base, '', _avatar, _chat), isNull);
    expect(
      (await db.loadSnapshot(
        _base,
        'alice',
        _avatar,
        _chat,
      ))?.messages.single.raw['mes'],
      '升级前 alice 的聊天',
    );
    expect(await db.loadSnapshot(_base, '', _avatar, _chat), isNull);
    expect(
      (await db.loadKv('alice-key', account: 'alice'))?.value,
      '升级前 alice 缓存',
    );
    expect(await db.loadKv('alice-key', account: ''), isNull);
    expect(
      (await db.loadPending(_base, 'alice', 'alice-req'))?.text,
      '升级前 alice 请求',
    );
    expect(await db.loadPending(_base, '', 'alice-req'), isNull);

    await db.saveRenderCache(_base, 'alice', 'alice.png|chat1', const [
      RenderCacheRow(
        requestKey: 'v4-upgrade',
        kind: 'markdown',
        output: '升级后写入',
        missingBody: false,
        cacheKey: 'ck',
      ),
    ]);
    final restored = await db.loadRenderCache(
      _base,
      'alice',
      'alice.png|chat1',
    );
    expect(restored.single.output, '升级后写入');
    await db.close();

    final tables = await _tableNames(path);
    expect(tables, contains('render_cache'));
    expect(tables, contains('draft'));
    expect(tables, isNot(contains('draft_v4')));
  });

  test('v5→v6 只为新表建空结构，旧数据原样保留且不自动归属阅读进度', () async {
    final path = await _newPath('v5_to_v6');
    await _createDb(path, 5, (db) async {
      await _createSnapshotTables(db, v4: true);
      await db.execute('''
        CREATE TABLE draft(
          base_url TEXT NOT NULL,
          account TEXT NOT NULL DEFAULT '',
          avatar TEXT NOT NULL,
          chat TEXT NOT NULL,
          text TEXT NOT NULL,
          updated_at INTEGER NOT NULL,
          PRIMARY KEY(base_url, account, avatar, chat)
        )''');
      final sid = await db.insert('snapshots', {
        'base_url': _base,
        'account': 'alice',
        'avatar': _avatar,
        'chat_file': _chat,
        'fetched_at': 10,
      });
      await db.insert('messages', {
        'snapshot_id': sid,
        'idx': 0,
        'payload': jsonEncode({
          'name': 'Alice',
          'is_user': false,
          'send_date': 'd',
          'mes': '升级前 alice 的聊天',
          'swipe_id': 0,
        }),
      });
      await db.insert('kv', {
        'key': 'alice-key',
        'account': 'alice',
        'json': jsonEncode('升级前 alice 缓存'),
        'fetched_at': 10,
      });
      await db.insert('draft', {
        'base_url': _base,
        'account': 'alice',
        'avatar': _avatar,
        'chat': _chat,
        'text': '升级前 alice 草稿',
        'updated_at': 1,
      });
    });

    final db = await AppDb.open(path: path);
    expect(await db.listReadingProgress(_base, 'alice'), isEmpty);
    expect(await db.loadReadingProgress(_base, '', _avatar, _chat), isNull);
    expect(
      (await db.loadSnapshot(
        _base,
        'alice',
        _avatar,
        _chat,
      ))?.messages.single.raw['mes'],
      '升级前 alice 的聊天',
    );
    expect(await db.loadDraft(_base, 'alice', _avatar, _chat), isNotNull);
    expect(await db.loadKv('alice-key', account: 'alice'), isNotNull);

    ReadingProgress record(
      String account,
      String chat,
      int floor,
      int savedAt,
    ) => ReadingProgress(
      baseUrl: _base,
      account: account,
      avatar: _avatar,
      chat: chat,
      floorIndex: floor,
      sendDate: 'd-$floor',
      isUser: false,
      swipeId: 0,
      contentVersion: 'v$floor',
      viewedSwipe: 0,
      viewedContentVersion: 'v$floor',
      stableIdentity: true,
      anchorFraction: 0.5,
      totalFloors: 2000,
      fetchedAt: 20,
      savedAt: savedAt,
    );
    await db.saveReadingProgress(record('alice', 'chat-a', 300, 100));
    await db.saveReadingProgress(record('bob', 'chat-b', 7, 200));
    expect(
      await db.loadReadingProgress(_base, 'alice', _avatar, 'chat-a'),
      isNotNull,
    );
    expect(
      await db.loadReadingProgress(_base, 'bob', _avatar, 'chat-a'),
      isNull,
    );
    expect(
      (await db.listReadingProgress(_base, 'alice')).single.chat,
      'chat-a',
    );
    expect(
      (await db.listReadingProgress('https://other.example', 'alice')),
      isEmpty,
    );
    await db.close();

    final tables = await _tableNames(path);
    expect(tables, containsAll(['reading_progress', 'draft', 'snapshots']));
    expect(tables, isNot(contains('draft_v4')));
    final reopened = await AppDb.open(path: path);
    expect(
      (await reopened.loadReadingProgress(
        _base,
        'alice',
        _avatar,
        'chat-a',
      ))?.floorIndex,
      300,
    );
    await reopened.deleteReadingProgress(_base, 'alice', _avatar, 'chat-a');
    expect(
      await reopened.loadReadingProgress(_base, 'alice', _avatar, 'chat-a'),
      isNull,
    );
    expect(await reopened.listReadingProgress(_base, 'bob'), hasLength(1));
    await reopened.close();
  });

  test('v6→v5 回滚打开不删库：旧表、草稿与待定保留，再升级可读回进度', () async {
    final path = await _newPath('v6_to_v5');
    final db = await AppDb.open(path: path);
    final record = ReadingProgress(
      baseUrl: _base,
      account: 'alice',
      avatar: _avatar,
      chat: _chat,
      floorIndex: 42,
      sendDate: 'd-42',
      isUser: false,
      swipeId: 0,
      contentVersion: 'v42',
      viewedSwipe: 0,
      viewedContentVersion: 'v42',
      stableIdentity: true,
      anchorFraction: 0.4,
      totalFloors: 2000,
      fetchedAt: 20,
      savedAt: 100,
    );
    await db.saveReadingProgress(record);
    await db.saveKv('v6-key', 'keep-kv', account: 'alice');
    await db.saveDraft(_base, 'alice', _avatar, _chat, 'keep-draft');
    await db.savePending(
      _base,
      'alice',
      PendingRequest(
        requestId: 'req-rollback',
        target: const RemoteTarget(avatar: _avatar, chat: _chat),
        action: RemoteActions.send,
        epoch: 'e1',
        state: PendingRequestState.queued,
        text: 'keep-pending',
        account: 'alice',
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    await db.close();

    // 模拟回滚到 v1.101：旧 App 只声明 user_version=5，没有 onDowngrade。
    // sqflite 默认只写回版本号，不删除、不重建数据库。
    final legacy = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(version: 5),
    );
    expect(await legacy.getVersion(), 5);
    expect(await legacy.query('draft'), hasLength(1));
    expect(await legacy.query('pending_request'), hasLength(1));
    expect(await legacy.query('kv'), hasLength(1));
    expect(await legacy.query('reading_progress'), hasLength(1));
    await legacy.close();

    final reopened = await AppDb.open(path: path);
    expect(
      (await reopened.loadReadingProgress(
        _base,
        'alice',
        _avatar,
        _chat,
      ))?.floorIndex,
      42,
    );
    expect(
      (await reopened.loadDraft(_base, 'alice', _avatar, _chat))?.text,
      'keep-draft',
    );
    expect(
      (await reopened.loadPending(_base, 'alice', 'req-rollback'))?.text,
      'keep-pending',
    );
    expect(
      (await reopened.loadKv('v6-key', account: 'alice'))?.value,
      'keep-kv',
    );
    await reopened.close();
  });

  test('v6→v7 只新增书签表；回滚到 v6 不丢旧数据，再升级可读回书签', () async {
    final path = await _newPath('v6_to_v7');
    // 先构造一个只到 v6 的旧库（包含旧表，无书签表）。
    final legacyV6 = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 6,
        onCreate: (db, _) async {
          await _createSnapshotTables(db, v4: true);
          await db.execute('''
            CREATE TABLE pending_request(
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
            'CREATE INDEX idx_pending_scope '
            'ON pending_request(base_url, account, avatar, chat)',
          );
          await db.execute('''
            CREATE TABLE draft(
              base_url TEXT NOT NULL,
              account TEXT NOT NULL DEFAULT '',
              avatar TEXT NOT NULL,
              chat TEXT NOT NULL,
              text TEXT NOT NULL,
              updated_at INTEGER NOT NULL,
              PRIMARY KEY(base_url, account, avatar, chat)
            )''');
          await db.execute('''
            CREATE TABLE render_cache(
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
          await db.execute('''
            CREATE TABLE reading_progress(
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
          await db.insert('draft', {
            'base_url': _base,
            'account': 'alice',
            'avatar': _avatar,
            'chat': _chat,
            'text': 'keep-v6-draft',
            'updated_at': 1,
          });
          await db.insert('reading_progress', {
            'base_url': _base,
            'account': 'alice',
            'avatar': _avatar,
            'chat': _chat,
            'floor_index': 42,
            'send_date': 'd-42',
            'is_user': 0,
            'swipe_id': 0,
            'content_version': 'v42',
            'viewed_swipe': 0,
            'viewed_content_version': 'v42',
            'stable_identity': 1,
            'anchor_fraction': 0.4,
            'total_floors': 2000,
            'fetched_at': 20,
            'saved_at': 100,
          });
          await db.insert('pending_request', {
            'request_id': 'v6-req',
            'base_url': _base,
            'account': 'alice',
            'avatar': _avatar,
            'chat': _chat,
            'action': 'send',
            'text': 'keep-v6-pending',
            'epoch': 'e1',
            'state': 'queued',
            'job_json': null,
            'error': '',
            'ref_json': null,
            'destination_json': null,
            'server_version': '0.1.22',
            'created_at': 1,
            'updated_at': 2,
          });
        },
      ),
    );
    await legacyV6.close();

    final upgraded = await AppDb.open(path: path);
    expect(AppDb.schemaVersion, 7);
    expect(await upgraded.loadDraft(_base, 'alice', _avatar, _chat), isNotNull);
    expect(
      (await upgraded.loadReadingProgress(
        _base,
        'alice',
        _avatar,
        _chat,
      ))?.floorIndex,
      42,
    );
    expect(
      (await upgraded.loadPending(_base, 'alice', 'v6-req'))?.text,
      'keep-v6-pending',
    );
    final bookmark = FloorBookmark(
      baseUrl: _base,
      account: 'alice',
      avatar: _avatar,
      chat: _chat,
      floorIndex: 42,
      sendDate: 'd-42',
      isUser: false,
      swipeId: 0,
      contentVersion: 'v42',
      viewedSwipe: 0,
      viewedContentVersion: 'v42',
      label: '迁移后书签',
      createdAt: 10,
      updatedAt: 10,
    );
    final bookmarkId = await upgraded.saveBookmark(bookmark);
    expect(bookmarkId, greaterThan(0));
    await upgraded.close();
    final tables = await _tableNames(path);
    expect(tables, contains('floor_bookmarks'));

    // 模拟旧 v1.102（schema v6）打开更新后的库：不能删表或清空数据。
    final rolledBack = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(version: 6),
    );
    expect(await rolledBack.getVersion(), 6);
    expect(await rolledBack.query('draft'), hasLength(1));
    expect(await rolledBack.query('pending_request'), hasLength(1));
    expect(await rolledBack.query('reading_progress'), hasLength(1));
    expect(await rolledBack.query('floor_bookmarks'), hasLength(1));
    await rolledBack.close();

    final reopened = await AppDb.open(path: path);
    expect(
      (await reopened.loadBookmark(bookmarkId, _base, 'alice'))?.label,
      '迁移后书签',
    );
    expect(
      (await reopened.loadDraft(_base, 'alice', _avatar, _chat))?.text,
      'keep-v6-draft',
    );
    await reopened.close();
  });
}
