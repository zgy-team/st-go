import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_protocol/st_protocol.dart';

ChatMessage _msg(int i, {String? text}) {
  final body = text ?? 'floor $i';
  return ChatMessage(
    index: i,
    name: 'Alice',
    isUser: false,
    sendDate: '2026-12-25 10:00:00',
    mes: body,
    swipeId: 0,
    swipes: [body],
    raw: {
      'name': 'Alice',
      'is_user': false,
      'send_date': '2026-12-25 10:00:00',
      'mes': body,
      'swipe_id': 0,
      'swipes': [body],
    },
  );
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test('快照窗口：2000 楼从尾部向前稳定分页，不重不漏', () async {
    final db = await AppDb.open(path: inMemoryDatabasePath);
    addTearDown(db.close);
    const base = 'https://st.test';
    const avatar = 'a.png';
    const chat = 'chat1';
    final all = [for (var i = 0; i < 2000; i++) _msg(i)];
    await db.saveSnapshot(base, 'alice', avatar, chat, all);

    final seen = <int>[];
    MessageWindow? window = await db.loadSnapshotWindow(
      base,
      'alice',
      avatar,
      chat,
      limit: 80,
    );
    expect(window, isNotNull);
    final fetchedAt = window!.fetchedAt;
    expect(fetchedAt, greaterThan(0));
    expect(window.totalCount, 2000);
    final tail = window;
    var current = window;
    var pages = 0;
    while (true) {
      pages++;
      expect(current.totalCount, 2000);
      expect(current.messages.length, lessThanOrEqualTo(80));
      expect(
        current.messages.map((m) => m.index).toList(),
        orderedEquals([...current.messages.map((m) => m.index)]..sort()),
      );
      seen.addAll(current.messages.map((m) => m.index));
      if (!current.hasMore) break;
      expect(current.oldestIndex, isNotNull);
      window = await db.loadSnapshotWindow(
        base,
        'alice',
        avatar,
        chat,
        beforeIndex: current.oldestIndex,
        limit: 80,
      );
      expect(window, isNotNull);
      current = window!;
      expect(current.fetchedAt, fetchedAt);
    }
    expect(pages, 25);
    expect(seen.length, 2000);
    expect(seen.toSet().length, 2000);
    expect(
      seen.toSet().toList()..sort(),
      orderedEquals([for (var i = 0; i < 2000; i++) i]),
    );
    expect(current.oldestIndex, 0);
    expect(current.hasMore, isFalse);
    expect(tail.messages.last.mes, 'floor 1999');
  });

  test('快照窗口：服务器、账号、角色、聊天文件互不串读', () async {
    final db = await AppDb.open(path: inMemoryDatabasePath);
    addTearDown(db.close);
    const a = 'https://a.test';
    const b = 'https://b.test';
    await db.saveSnapshot(a, 'alice', 'a.png', 'chat1', [_msg(0, text: 'A')]);
    await db.saveSnapshot(b, 'alice', 'a.png', 'chat1', [_msg(0, text: 'B')]);
    await db.saveSnapshot(a, 'bob', 'a.png', 'chat1', [_msg(0, text: 'BOB')]);
    await db.saveSnapshot(a, 'alice', 'b.png', 'chat1', [
      _msg(0, text: 'OTHER_AVATAR'),
    ]);
    await db.saveSnapshot(a, 'alice', 'a.png', 'chat2', [
      _msg(0, text: 'OTHER_CHAT'),
    ]);

    Future<String?> textOf(
      String base,
      String account,
      String avatar,
      String chat,
    ) async {
      final w = await db.loadSnapshotWindow(base, account, avatar, chat);
      return w?.messages.single.mes;
    }

    expect(await textOf(a, 'alice', 'a.png', 'chat1'), 'A');
    expect(await textOf(b, 'alice', 'a.png', 'chat1'), 'B');
    expect(await textOf(a, 'bob', 'a.png', 'chat1'), 'BOB');
    expect(await textOf(a, 'alice', 'b.png', 'chat1'), 'OTHER_AVATAR');
    expect(await textOf(a, 'alice', 'a.png', 'chat2'), 'OTHER_CHAT');
    expect(await db.loadSnapshotWindow(a, 'bob', 'b.png', 'chat1'), isNull);

    final repo = StRepository(
      client: SillyTavernClient(baseUrl: a),
      db: db,
      account: 'alice',
    );
    final viaRepo = await repo.cachedChatWindow(
      'a.png',
      'chat1.jsonl',
      limit: 5,
    );
    expect(viaRepo?.messages.single.mes, 'A');
    expect(viaRepo?.totalCount, 1);
  });

  test('快照窗口：差量更新与删除后窗口只反映新快照，旧版本兼容读取', () async {
    final db = await AppDb.open(path: inMemoryDatabasePath);
    addTearDown(db.close);
    const base = 'https://st.test';
    final first = [for (var i = 0; i < 120; i++) _msg(i, text: 'v1-$i')];
    await db.saveSnapshot(base, 'alice', 'a.png', 'chat1', first);

    final second = [
      for (var i = 0; i < 110; i++)
        _msg(i, text: i == 105 ? 'edited' : 'v2-$i'),
    ];
    await db.saveSnapshot(base, 'alice', 'a.png', 'chat1', second);

    var window = await db.loadSnapshotWindow(
      base,
      'alice',
      'a.png',
      'chat1',
      limit: 20,
    );
    expect(window!.messages.map((m) => m.index), [
      for (var i = 90; i < 110; i++) i,
    ]);
    expect(window.hasMore, isTrue);
    expect(window.oldestIndex, 90);
    expect(window.totalCount, 110);
    expect(window.messages[15].mes, 'edited');
    expect(window.messages.first.mes, 'v2-90');

    window = await db.loadSnapshotWindow(
      base,
      'alice',
      'a.png',
      'chat1',
      beforeIndex: window.oldestIndex,
      limit: 100,
    );
    expect(window!.messages.length, 90);
    expect(window.messages.first.index, 0);
    expect(window.messages.last.index, 89);
    expect(window.hasMore, isFalse);
    expect(window.totalCount, 110);
    expect(window.messages.every((m) => m.mes.startsWith('v2-')), isTrue);

    final full = await db.loadSnapshot(base, 'alice', 'a.png', 'chat1');
    expect(full!.messages.length, 110);
    expect(full.messages[105].mes, 'edited');
  });

  test('快照窗口：空快照、越界翻页与非法 limit 的边界行为', () async {
    final db = await AppDb.open(path: inMemoryDatabasePath);
    addTearDown(db.close);
    const base = 'https://st.test';
    await expectLater(
      db.loadSnapshotWindow(base, 'alice', 'a.png', 'chat1', limit: 0),
      throwsArgumentError,
    );
    await db.saveSnapshot(base, 'alice', 'a.png', 'chat1', [_msg(0), _msg(1)]);
    final beforeOldest = await db.loadSnapshotWindow(
      base,
      'alice',
      'a.png',
      'chat1',
      beforeIndex: 0,
    );
    expect(beforeOldest, isNotNull);
    expect(beforeOldest!.messages, isEmpty);
    expect(beforeOldest.hasMore, isFalse);
    expect(beforeOldest.oldestIndex, isNull);
    expect(beforeOldest.totalCount, 2);

    await db.saveSnapshot(base, 'alice', 'a.png', 'chat1', []);
    final empty = await db.loadSnapshotWindow(base, 'alice', 'a.png', 'chat1');
    expect(empty, isNotNull);
    expect(empty!.messages, isEmpty);
    expect(empty.hasMore, isFalse);
    expect(empty.oldestIndex, isNull);
    expect(empty.totalCount, 0);
  });

  test('损坏的缓存行保留原楼层位置，后续楼层不错位，重新同步后自愈', () async {
    final dir = await Directory.systemTemp.createTemp('stgo_corrupt_row_');
    addTearDown(() => dir.delete(recursive: true));
    final path = p.join(dir.path, 'state.db');
    const base = 'https://st.test';
    const avatar = 'a.png';
    const chat = 'chat1';
    var db = await AppDb.open(path: path);
    await db.saveSnapshot(base, 'alice', avatar, chat, [
      for (var i = 0; i < 6; i++) _msg(i, text: 'floor $i'),
    ]);
    await db.close();

    // 模拟磁盘/进程异常后的三类坏数据：非法 JSON、非对象 JSON、非文本 payload。
    final raw = await databaseFactory.openDatabase(path);
    try {
      await raw.rawUpdate('UPDATE messages SET payload = ? WHERE idx = ?', [
        '{not-json',
        1,
      ]);
      await raw.rawUpdate('UPDATE messages SET payload = ? WHERE idx = ?', [
        '[1, 2]',
        3,
      ]);
      await raw.rawUpdate('UPDATE messages SET payload = 42 WHERE idx = 4');
    } finally {
      await raw.close();
    }

    db = await AppDb.open(path: path);
    addTearDown(db.close);
    final full = await db.loadSnapshot(base, 'alice', avatar, chat);
    expect(full, isNotNull);
    expect(full!.messages.map((m) => m.index), [0, 1, 2, 3, 4, 5]);
    expect(full.messages[0].mes, 'floor 0');
    expect(full.messages[2].mes, 'floor 2');
    expect(full.messages[5].mes, 'floor 5');
    for (final i in [1, 3, 4]) {
      expect(full.messages[i].mes, contains('本地缓存'));
      expect(full.messages[i].isSystem, isTrue);
      expect(full.messages[i].raw, isEmpty, reason: '占位行不得生成可执行楼层引用');
    }

    final tail = await db.loadSnapshotWindow(
      base,
      'alice',
      avatar,
      chat,
      limit: 2,
    );
    expect(tail, isNotNull);
    expect(tail!.totalCount, 6);
    expect(tail.messages.map((m) => m.index), [4, 5]);
    expect(tail.hasMore, isTrue);
    expect(tail.oldestIndex, 4);
    expect(tail.messages.last.mes, 'floor 5');

    final middle = await db.loadSnapshotWindow(
      base,
      'alice',
      avatar,
      chat,
      beforeIndex: tail.oldestIndex,
      limit: 2,
    );
    expect(middle, isNotNull);
    expect(middle!.messages.map((m) => m.index), [2, 3]);
    expect(middle.hasMore, isTrue);
    expect(middle.oldestIndex, 2);

    final oldest = await db.loadSnapshotWindow(
      base,
      'alice',
      avatar,
      chat,
      beforeIndex: middle.oldestIndex,
      limit: 2,
    );
    expect(oldest, isNotNull);
    expect(oldest!.messages.map((m) => m.index), [0, 1]);
    expect(oldest.hasMore, isFalse);
    expect(oldest.oldestIndex, 0);

    // 下一份正常快照只替换内容变化的行；坏行必须被真实正文覆盖。
    await db.saveSnapshot(base, 'alice', avatar, chat, [
      for (var i = 0; i < 6; i++) _msg(i, text: 'fresh $i'),
    ]);
    final healed = await db.loadSnapshot(base, 'alice', avatar, chat);
    expect(healed, isNotNull);
    expect(healed!.messages.map((m) => m.index), [0, 1, 2, 3, 4, 5]);
    for (var i = 0; i < 6; i++) {
      expect(healed.messages[i].mes, 'fresh $i');
      expect(healed.messages[i].isSystem, isFalse);
    }
  });

  test('快照落盘最终版本门失败时回滚整个事务，不影响已有缓存', () async {
    final db = await AppDb.open(path: inMemoryDatabasePath);
    addTearDown(db.close);
    const base = 'https://st.test';
    const avatar = 'a.png';
    const chat = 'chat1';
    await db.saveSnapshot(base, 'alice', avatar, chat, [
      _msg(0, text: 'A1 基线'),
    ]);

    var checks = 0;
    final saved = await db.saveSnapshot(base, 'alice', avatar, chat, [
      _msg(0, text: 'A2 陈旧'),
      _msg(1, text: 'A2 新增楼层'),
    ], stillCurrent: () => ++checks < 2);
    expect(checks, 2, reason: '事务开始与提交前都必须检查版本门');
    expect(saved, isFalse, reason: '版本门在写入后失败必须回滚并返回 false');
    final rolledBack = await db.loadSnapshot(base, 'alice', avatar, chat);
    expect(rolledBack!.messages.single.mes, 'A1 基线');
    expect(rolledBack.messages, hasLength(1));

    final accepted = await db.saveSnapshot(base, 'alice', avatar, chat, [
      _msg(0, text: 'A3 最新'),
    ], stillCurrent: () => true);
    expect(accepted, isTrue);
    final updated = await db.loadSnapshot(base, 'alice', avatar, chat);
    expect(updated!.messages.single.mes, 'A3 最新');
  });
}
