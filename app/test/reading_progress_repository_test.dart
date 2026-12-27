import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/reading_progress.dart';
import 'package:st_go/core/repository.dart';

ReadingProgress _record({
  required String baseUrl,
  required String account,
  required String avatar,
  required String chat,
  int floor = 0,
  int savedAt = 1,
}) => ReadingProgress(
  baseUrl: baseUrl,
  account: account,
  avatar: avatar,
  chat: chat,
  floorIndex: floor,
  sendDate: 'date-$floor',
  isUser: false,
  swipeId: 0,
  contentVersion: 'v-$floor',
  viewedSwipe: 0,
  viewedContentVersion: 'v-$floor',
  stableIdentity: true,
  anchorFraction: 0.3,
  totalFloors: 100,
  fetchedAt: 10,
  savedAt: savedAt,
);

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test(
    'repository reading progress is scoped by server and authenticated account',
    () async {
      final dir = await Directory.systemTemp.createTemp('stgo_progress_repo_');
      addTearDown(() async {
        try {
          if (await dir.exists()) await dir.delete(recursive: true);
        } on FileSystemException {
          // 测试结束由系统回收临时目录。
        }
      });
      final db = await AppDb.open(path: p.join(dir.path, 'progress.db'));
      addTearDown(db.close);
      const base = 'https://chat.example';
      const otherBase = 'https://other.example';
      final alice = StRepository(
        client: SillyTavernClient(baseUrl: base),
        db: db,
        account: 'alice',
      );
      final bob = StRepository(
        client: SillyTavernClient(baseUrl: base),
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

      await alice.saveReadingProgress(
        _record(
          baseUrl: base,
          account: 'alice',
          avatar: 'alice.png',
          chat: 'chat1',
          floor: 300,
          savedAt: 10,
        ),
      );
      await bob.saveReadingProgress(
        _record(
          baseUrl: base,
          account: 'bob',
          avatar: 'bob.png',
          chat: 'secret',
          floor: 42,
          savedAt: 20,
        ),
      );
      await other.saveReadingProgress(
        _record(
          baseUrl: otherBase,
          account: 'alice',
          avatar: 'alice.png',
          chat: 'chat1',
          floor: 7,
          savedAt: 30,
        ),
      );

      expect(
        (await alice.loadReadingProgress(
          'alice.png',
          'chat1.jsonl',
        ))?.floorIndex,
        300,
      );
      expect(await alice.loadReadingProgress('alice.png', 'secret'), isNull);
      expect(await alice.loadReadingProgress('bob.png', 'secret'), isNull);
      expect((await alice.listReadingProgress()).single.floorIndex, 300);
      expect((await bob.listReadingProgress()).single.floorIndex, 42);
      expect(
        (await other.loadReadingProgress('alice.png', 'chat1'))?.floorIndex,
        7,
      );

      await expectLater(
        alice.saveReadingProgress(
          _record(
            baseUrl: base,
            account: 'bob',
            avatar: 'alice.png',
            chat: 'chat1',
          ),
        ),
        throwsStateError,
      );
      await expectLater(
        alice.saveReadingProgress(
          _record(
            baseUrl: otherBase,
            account: 'alice',
            avatar: 'alice.png',
            chat: 'chat1',
          ),
        ),
        throwsStateError,
      );
      await expectLater(
        alice.saveReadingProgress(
          _record(baseUrl: base, account: 'alice', avatar: '', chat: 'chat1'),
        ),
        throwsStateError,
      );

      // 即使调用方把 `.jsonl` 传给保存，也必须与读取/删除以及列表使用同一键。
      await alice.saveReadingProgress(
        _record(
          baseUrl: base,
          account: 'alice',
          avatar: 'alice.png',
          chat: 'chat1.jsonl',
          floor: 301,
          savedAt: 11,
        ),
      );
      expect(
        (await alice.loadReadingProgress('alice.png', 'chat1'))?.floorIndex,
        301,
      );
      expect(
        (await alice.listReadingProgress()).where((p) => p.chat == 'chat1'),
        hasLength(1),
      );
      expect((await alice.listReadingProgress()).single.floorIndex, 301);

      await alice.deleteReadingProgress('alice.png', 'chat1.jsonl');
      expect(await alice.loadReadingProgress('alice.png', 'chat1'), isNull);
      expect(await bob.loadReadingProgress('secret', 'x'), isNull);
      expect((await bob.listReadingProgress()).single.floorIndex, 42);
      expect((await other.listReadingProgress()).single.floorIndex, 7);
    },
  );
}
