import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/session_store.dart';
import 'package:st_go/state/providers.dart';

/// 只实现正文标签读写所需的 KV 子集；加载可以卡在 gate 上，复现旧值晚到。
class _DelayedTagsDb implements AppDb {
  final Completer<void> gate = Completer<void>();
  final Map<String, ({Object? value, int fetchedAt})> rows = {};

  String _id(String key, String account) => '$account|$key';

  @override
  Future<({Object? value, int fetchedAt})?> loadKv(
    String key, {
    String account = '',
  }) async {
    // 在等待前取到旧快照，模拟查询已经读到旧值、结果晚于用户保存才送达。
    final snapshot = rows[_id(key, account)];
    await gate.future;
    return snapshot;
  }

  @override
  Future<void> saveKv(String key, Object? value, {String account = ''}) async {
    rows[_id(key, account)] = (value: value, fetchedAt: 1);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('全局正文标签：初始加载晚到不会覆盖刚保存的用户标签', () async {
    const base = 'https://st.test';
    const handle = 'alice';
    final db = _DelayedTagsDb();
    db.rows['$handle|${readerTagsKvKey(base)}'] = (
      value: <String>['content'],
      fetchedAt: 1,
    );
    final container = ProviderContainer.test(
      overrides: [
        appDbProvider.overrideWithValue(db),
        initialSessionProvider.overrideWithValue(
          StoredSession(
            baseUrl: base,
            handle: handle,
            client: {
              'baseUrl': base,
              'cookies': <String, Object?>{},
              'csrf': 'tok',
            },
          ),
        ),
      ],
    );

    // 触发 build 后先让微任务里的 _load 跑到 gate；此刻旧值还没回来。
    container.listen(readerTagsProvider, (_, _) {});
    await Future<void>.delayed(Duration.zero);
    expect(
      await container.read(readerTagsProvider.notifier).setTags('narrative'),
      isTrue,
    );
    expect(container.read(readerTagsProvider), const ['narrative']);

    // 旧值随后到达：必须被丢弃，不能把用户刚保存的标签改回去。
    db.gate.complete();
    await Future<void>.delayed(Duration.zero);
    expect(container.read(readerTagsProvider), const ['narrative']);
    expect(db.rows['$handle|${readerTagsKvKey(base)}']!.value, const [
      'narrative',
    ]);
  });

  test('全局正文标签：恢复默认后旧值晚到不会把默认值改回去', () async {
    const base = 'https://st.test';
    const handle = 'alice';
    final db = _DelayedTagsDb();
    db.rows['$handle|${readerTagsKvKey(base)}'] = (
      value: <String>['narrative'],
      fetchedAt: 1,
    );
    final container = ProviderContainer.test(
      overrides: [
        appDbProvider.overrideWithValue(db),
        initialSessionProvider.overrideWithValue(
          StoredSession(
            baseUrl: base,
            handle: handle,
            client: {
              'baseUrl': base,
              'cookies': <String, Object?>{},
              'csrf': 'tok',
            },
          ),
        ),
      ],
    );

    container.listen(readerTagsProvider, (_, _) {});
    await Future<void>.delayed(Duration.zero);
    await container.read(readerTagsProvider.notifier).reset();
    expect(container.read(readerTagsProvider), const ['content']);

    db.gate.complete();
    await Future<void>.delayed(Duration.zero);
    expect(container.read(readerTagsProvider), const ['content']);
    expect(db.rows['$handle|${readerTagsKvKey(base)}']!.value, const [
      'content',
    ]);
  });
}
