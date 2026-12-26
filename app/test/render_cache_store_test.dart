import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_render_assets/st_render_assets.dart';

const _base = 'https://chat.example';

RenderCacheRow _row(
  String key, {
  String output = '显示正文',
  String kind = 'markdown',
  bool missing = false,
}) => RenderCacheRow(
  requestKey: key,
  kind: kind,
  output: output,
  missingBody: missing,
  cacheKey: 'cache-$key',
);

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory dir;
  late AppDb db;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('stgo_render_cache_store_');
    db = await AppDb.open(path: p.join(dir.path, 'state.db'));
  });

  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  test('持久缓存按服务器、账号、聊天、请求 key 隔离，覆盖写入并保留缺失正文标记', () async {
    await db.saveRenderCache(_base, 'alice', 'alice.png|chat1', [
      _row('k1', output: '甲旧', missing: true),
    ]);
    await db.saveRenderCache(_base, 'alice', 'alice.png|chat1', [
      _row('k1', output: '甲新'),
      _row('k2', output: '乙'),
    ]);
    await db.saveRenderCache(_base, 'bob', 'alice.png|chat1', [
      _row('k1', output: 'Bob 同聊天'),
    ]);
    await db.saveRenderCache(_base, 'alice', 'bob.png|chat1', [
      _row('k1', output: '其他聊天'),
    ]);
    await db.saveRenderCache(
      'https://other.example',
      'alice',
      'alice.png|chat1',
      [_row('k1', output: '其他服务器')],
    );

    final alice = await db.loadRenderCache(_base, 'alice', 'alice.png|chat1');
    expect(alice.map((r) => r.requestKey), containsAll(['k1', 'k2']));
    expect(alice.firstWhere((r) => r.requestKey == 'k1').output, '甲新');
    expect(alice.firstWhere((r) => r.requestKey == 'k1').missingBody, isFalse);

    expect(
      (await db.loadRenderCache(_base, 'bob', 'alice.png|chat1')).single.output,
      'Bob 同聊天',
    );
    expect(
      (await db.loadRenderCache(_base, 'alice', 'bob.png|chat1')).single.output,
      '其他聊天',
    );
    expect(
      (await db.loadRenderCache(
        'https://other.example',
        'alice',
        'alice.png|chat1',
      )).single.output,
      '其他服务器',
    );
    expect(
      await db.loadRenderCache(_base, 'carol', 'alice.png|chat1'),
      isEmpty,
    );

    await db.saveRenderCache(_base, 'alice', 'alice.png|chat1', [
      _row('k3', output: '', missing: true),
    ]);
    final missing = await db.loadRenderCache(_base, 'alice', 'alice.png|chat1');
    expect(missing.firstWhere((r) => r.requestKey == 'k3').missingBody, isTrue);
    expect(
      await db.loadRenderCache(_base, 'alice', 'alice.png|chat1', limit: 0),
      isEmpty,
    );
  });

  test('同一账号最多保留最近 20 个聊天，读取刷新 LRU 且不跨账号淘汰', () async {
    await db.saveRenderCache('https://other.example', 'alice', 'chat0', [
      _row('k', output: '另一服务器的旧聊天'),
    ], now: 1);
    for (var i = 0; i < 21; i++) {
      await db.saveRenderCache(_base, 'alice', 'chat$i', [
        _row('k', output: '聊天 $i'),
      ], now: 1000 + i);
    }
    expect(await db.loadRenderCache(_base, 'alice', 'chat0'), isEmpty);
    expect(
      (await db.loadRenderCache(_base, 'alice', 'chat20')).single.output,
      '聊天 20',
    );
    expect((await db.loadRenderCache(_base, 'bob', 'chat1')), isEmpty);

    // 读取 chat1 刷新其 hit_at，再新增 chat21 时应淘汰最旧的 chat2。
    expect(
      (await db.loadRenderCache(
        _base,
        'alice',
        'chat1',
        now: 2000,
      )).single.output,
      '聊天 1',
    );
    await db.saveRenderCache(_base, 'alice', 'chat21', [
      _row('k', output: '聊天 21'),
    ], now: 3000);
    expect(await db.loadRenderCache(_base, 'alice', 'chat2'), isEmpty);
    expect(
      (await db.loadRenderCache(_base, 'alice', 'chat1')).single.output,
      '聊天 1',
    );
    expect(
      (await db.loadRenderCache(_base, 'alice', 'chat21')).single.output,
      '聊天 21',
    );
    expect(
      (await db.loadRenderCache(
        'https://other.example',
        'alice',
        'chat0',
      )).single.output,
      '另一服务器的旧聊天',
    );
  });

  test('同一聊天最多保留最近 300 条，超出后淘汰最旧请求', () async {
    await db.saveRenderCache(_base, 'alice', 'alice.png|chat1', [
      for (var i = 0; i < 305; i++) _row('k$i', output: '正文 $i'),
    ], now: 5000);
    final rows = await db.loadRenderCache(_base, 'alice', 'alice.png|chat1');
    expect(rows, hasLength(AppDb.renderCacheMaxEntriesPerChat));
    final keys = rows.map((r) => r.requestKey).toSet();
    expect(keys, isNot(contains('k0')));
    expect(keys, isNot(contains('k4')));
    expect(keys, containsAll(['k5', 'k150', 'k304']));
  });

  test('账号总字节预算按 UTF-8 字节裁剪，单条超预算结果不落盘', () async {
    // 每条 2 MiB；按最近写入优先保留 4 条（8 MiB），最旧一条被字节预算淘汰。
    final chunk = 'x' * (2 * 1024 * 1024);
    await db.saveRenderCache(_base, 'alice', 'alice.png|chat1', [
      for (var i = 0; i < 5; i++) _row('big$i', output: chunk),
    ], now: 7000);
    final kept = await db.loadRenderCache(_base, 'alice', 'alice.png|chat1');
    expect(kept, hasLength(4));
    expect(
      kept.map((r) => r.requestKey),
      containsAll(['big1', 'big2', 'big3', 'big4']),
    );
    expect(kept.map((r) => r.requestKey), isNot(contains('big0')));

    final huge = 'y' * (AppDb.renderCacheMaxBytesPerAccount + 1);
    await db.saveRenderCache(_base, 'alice', 'alice.png|chat2', [
      _row('huge', output: huge),
    ], now: 8000);
    expect(
      await db.loadRenderCache(_base, 'alice', 'alice.png|chat2'),
      isEmpty,
    );
  });

  test('仓库层映射 markdown/html/缺失正文并跳过未来未知 kind', () async {
    final repo = StRepository(
      client: SillyTavernClient(baseUrl: _base),
      db: db,
      account: 'alice',
    );
    await repo.saveRenderCache('alice.png|chat1', {
      'md-key': const DisplayResult(
        text: '**加粗**',
        mode: DisplayRenderMode.markdown,
        cacheKey: 'ck-md',
      ),
      'missing-key': const DisplayResult(
        text: '',
        mode: DisplayRenderMode.html,
        cacheKey: 'ck-missing',
        missingBody: true,
      ),
    });
    await db.saveRenderCache(_base, 'alice', 'alice.png|chat1', [
      _row('future-key', output: '未来格式', kind: 'future-mode'),
    ]);

    final restored = await repo.loadRenderCache('alice.png|chat1');
    expect(
      restored.map((r) => r.requestKey),
      containsAll(['md-key', 'missing-key']),
    );
    expect(restored.map((r) => r.requestKey), isNot(contains('future-key')));
    final md = restored.firstWhere((r) => r.requestKey == 'md-key').result;
    expect(md.text, '**加粗**');
    expect(md.mode, DisplayRenderMode.markdown);
    expect(md.cacheKey, 'ck-md');
    expect(md.missingBody, isFalse);
    final missing = restored
        .firstWhere((r) => r.requestKey == 'missing-key')
        .result;
    expect(missing.mode, DisplayRenderMode.html);
    expect(missing.missingBody, isTrue);

    final bobRepo = StRepository(
      client: SillyTavernClient(baseUrl: _base),
      db: db,
      account: 'bob',
    );
    expect(await bobRepo.loadRenderCache('alice.png|chat1'), isEmpty);
  });
}
