import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/bookmarks.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/features/reader/swipe.dart';
import 'package:st_protocol/st_protocol.dart';

const _base = 'https://chat.example';
const _avatar = 'alice.png';
const _chat = 'chat1';

List<ChatMessage> _messages({List<String?>? overrides}) => [
  for (var i = 0; i < 8; i++)
    ChatMessage(
      index: i,
      name: i.isEven ? 'Alice' : 'You',
      isUser: i.isOdd,
      sendDate: '2026-12-25 10:00:$i',
      mes: (i < (overrides?.length ?? 0) ? overrides![i] : null) ?? '第 $i 楼正文',
      swipeId: 0,
      swipes: i == 2
          ? ['第 2 楼正文', '第 2 楼候选 A', '第 2 楼候选 B']
          : [
              (i < (overrides?.length ?? 0) ? overrides![i] : null) ??
                  '第 $i 楼正文',
            ],
    ),
];

String _version(ChatMessage m, int swipe) =>
    contentVersion(mes: swipeText(m, swipe), name: m.name, type: m.extraType);

FloorBookmark _bookmark(
  ChatMessage m, {
  int? id,
  String baseUrl = _base,
  String account = 'alice',
  String avatar = _avatar,
  String chat = _chat,
  int floor = 2,
  int viewedSwipe = 0,
  String? contentOverride,
  String? viewedContentOverride,
  String label = '',
  int createdAt = 1,
  int updatedAt = 1,
}) => FloorBookmark(
  id: id,
  baseUrl: baseUrl,
  account: account,
  avatar: avatar,
  chat: chat,
  floorIndex: floor,
  sendDate: m.sendDate,
  isUser: m.isUser,
  swipeId: m.swipeId,
  contentVersion: contentOverride ?? _version(m, 0),
  viewedSwipe: viewedSwipe,
  viewedContentVersion: viewedContentOverride ?? _version(m, viewedSwipe),
  label: label,
  createdAt: createdAt,
  updatedAt: updatedAt,
);

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('resolveFloorBookmark', () {
    test('原楼稳定身份命中：位置变化仍跟随原楼，正文版本变化仅提示不跳别楼', () {
      final original = _messages();
      final b = _bookmark(original[2], label: '雨夜');

      // 顶部插入新楼后，原第 2 楼移动到下标 5；不能按旧下标跳到别的楼。
      final shifted = [
        for (var i = 0; i < 3; i++)
          ChatMessage(
            index: i,
            name: 'Before',
            isUser: false,
            sendDate: '2026-12-24 09:00:$i',
            mes: '新来的前楼 $i',
            swipeId: 0,
          ),
        ...original,
      ];
      final exact = resolveFloorBookmark(b, shifted);
      expect(exact.floor, 5);
      expect(exact.exact, isTrue);
      expect(exact.missing, isFalse);
      expect(b.displayTitle, '雨夜');

      final edited = _messages(overrides: [null, null, '电脑改写了原楼']);
      final changed = resolveFloorBookmark(b, edited);
      expect(changed.floor, 2);
      expect(changed.contentChanged, isTrue);
      expect(changed.exact, isFalse);
      expect(changed.notice, contains('内容或 swipe 已更新'));
    });

    test('只读候选版本在内容一致时恢复，候选被改写或删掉时回退当前版本', () {
      final original = _messages();
      final b = _bookmark(original[2], viewedSwipe: 1);
      final stillThere = resolveFloorBookmark(b, original);
      expect(stillThere.floor, 2);
      expect(stillThere.viewedSwipe, 1);
      expect(stillThere.exact, isTrue);

      final candidateChanged = _messages();
      final m = candidateChanged[2];
      candidateChanged[2] = ChatMessage(
        index: m.index,
        name: m.name,
        isUser: m.isUser,
        sendDate: m.sendDate,
        mes: m.mes,
        swipeId: m.swipeId,
        swipes: [m.swipes[0], '候选已被改写', m.swipes[2]],
      );
      final changed = resolveFloorBookmark(b, candidateChanged);
      expect(changed.floor, 2);
      expect(changed.viewedSwipe, isNull);
      expect(changed.viewedSwipeChanged, isTrue);
      expect(changed.notice, contains('候选版本已变化'));

      final candidateRemoved = _messages();
      final rm = candidateRemoved[2];
      candidateRemoved[2] = ChatMessage(
        index: rm.index,
        name: rm.name,
        isUser: rm.isUser,
        sendDate: rm.sendDate,
        mes: rm.mes,
        swipeId: rm.swipeId,
        swipes: [rm.swipes[0]],
      );
      final removed = resolveFloorBookmark(b, candidateRemoved);
      expect(removed.floor, 2);
      expect(removed.viewedSwipe, isNull);
      expect(removed.viewedSwipeChanged, isTrue);
    });

    test('原楼被删后明确缺失，绝不凭旧下标跳另一楼', () {
      final original = _messages();
      final b = _bookmark(original[2]);
      final withoutTarget = [
        for (var i = 0; i < original.length; i++)
          if (i != 2) original[i],
      ];
      final deleted = resolveFloorBookmark(b, withoutTarget);
      expect(deleted.floor, isNull);
      expect(deleted.missing, isTrue);
      expect(deleted.notice, '原楼已不在当前聊天中，书签未跳转');

      // 重复时间戳导致身份不再唯一：不能猜 Object 中的第一个或旧下标。
      final duplicated = _messages();
      final dup = duplicated[5];
      duplicated[5] = ChatMessage(
        index: dup.index,
        name: dup.name,
        isUser: dup.isUser,
        sendDate: duplicated[2].sendDate,
        mes: '另一楼碰巧同时间戳',
        swipeId: 0,
      );
      final ambiguous = resolveFloorBookmark(b, duplicated);
      expect(ambiguous.floor, isNull);
      expect(ambiguous.missing, isTrue);
      expect(ambiguous.notice, contains('无法确认'));
    });
  });

  test('repository：跨聊天列表按角色、账号和服务器隔离；同名原楼更新保持 id', () async {
    final dir = await Directory.systemTemp.createTemp('stgo_bookmark_repo_');
    addTearDown(() async {
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } on FileSystemException {
        // 临时目录由系统回收。
      }
    });
    final db = await AppDb.open(path: p.join(dir.path, 'bookmarks.db'));
    addTearDown(db.close);
    const otherBase = 'https://other.example';
    final alice = StRepository(
      client: SillyTavernClient(baseUrl: _base),
      db: db,
      account: 'alice',
    );
    final bob = StRepository(
      client: SillyTavernClient(baseUrl: _base),
      db: db,
      account: 'bob',
    );
    final other = StRepository(
      client: SillyTavernClient(baseUrl: otherBase),
      db: db,
      account: 'alice',
    );
    addTearDown(() {
      alice.client.close();
      bob.client.close();
      other.client.close();
    });
    final msgs = _messages();
    final firstId = await alice.saveBookmark(
      _bookmark(
        msgs[2],
        baseUrl: '$_base/',
        label: '第一版',
        createdAt: 10,
        updatedAt: 10,
      ),
    );
    final secondId = await alice.saveBookmark(
      _bookmark(
        msgs[5],
        chat: 'chat2.jsonl',
        floor: 5,
        label: '另一聊天',
        createdAt: 20,
        updatedAt: 20,
      ),
    );
    await bob.saveBookmark(_bookmark(msgs[2], account: 'bob', label: 'Bob 的'));
    await other.saveBookmark(
      _bookmark(msgs[2], baseUrl: otherBase, label: '另一服务器'),
    );
    await alice.saveBookmark(
      _bookmark(msgs[2], label: '同名原楼更新', createdAt: 99, updatedAt: 30),
    );

    final listed = await alice.listBookmarks(avatar: _avatar);
    expect(listed.map((b) => b.id), [firstId, secondId]);
    final same = listed.first;
    expect(same.label, '同名原楼更新');
    expect(same.baseUrl, _base, reason: '书签应规范化为仓库的服务器身份');
    expect(same.createdAt, 10, reason: '更新同一楼应保留创建时间');
    expect(same.updatedAt, 30);
    expect(same.chat, 'chat1');
    expect((await bob.listBookmarks(avatar: _avatar)).single.label, 'Bob 的');
    expect((await other.listBookmarks(avatar: _avatar)).single.label, '另一服务器');
    expect(await alice.listBookmarks(avatar: 'bob.png'), isEmpty);
    expect(await bob.loadBookmark(firstId), isNull);
    expect((await alice.loadBookmark(firstId))?.label, '同名原楼更新');

    await expectLater(
      alice.saveBookmark(_bookmark(msgs[2], account: 'bob')),
      throwsStateError,
    );
    await expectLater(
      alice.saveBookmark(
        _bookmark(msgs[2], baseUrl: otherBase, label: '不允许的跨服写入'),
      ),
      throwsStateError,
    );
    expect((await alice.listBookmarks(avatar: _avatar)).first.label, '同名原楼更新');
    expect((await other.listBookmarks(avatar: _avatar)).single.label, '另一服务器');
    await alice.deleteBookmark(firstId);
    expect(await alice.loadBookmark(firstId), isNull);
    expect((await bob.listBookmarks(avatar: _avatar)).single.label, 'Bob 的');
  });
}
