import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/core/session_store.dart';
import 'package:st_go/core/sync_coordinator.dart';
import 'package:st_go/features/reader/reader_page.dart';
import 'package:st_go/features/settings/settings_page.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

class _KvDb implements AppDb {
  final Map<String, ({Object? value, int fetchedAt})> rows = {};

  String _id(String key, String account) => '$account|$key';

  @override
  Future<({Object? value, int fetchedAt})?> loadKv(
    String key, {
    String account = '',
  }) async => rows[_id(key, account)];

  @override
  Future<void> saveKv(String key, Object? value, {String account = ''}) async {
    rows[_id(key, account)] = (value: value, fetchedAt: 1);
  }

  @override
  Future<void> deleteKv(String key, {String account = ''}) async {
    rows.remove(_id(key, account));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _base = 'https://st.test';

StoredSession _stored(String handle) => StoredSession(
  baseUrl: _base,
  handle: handle,
  client: {'baseUrl': _base, 'cookies': <String, Object?>{}, 'csrf': 'tok'},
);

Future<void> _settle() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

class _FakeClient extends SillyTavernClient {
  _FakeClient() : super(baseUrl: 'http://127.0.0.1:1');

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async {
    return const RemoteObserve(
      epoch: 'ep-1',
      serverVersion: '0.1.22',
      online: true,
      workerPresence: 'fresh',
      ready: true,
      tagProtocol: 2,
      tagStatus: 'ready',
      chatVersion: 'v1',
    );
  }

  @override
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) async => [
    ChatMessage(
      index: 0,
      name: 'Alice',
      isUser: false,
      sendDate: '2026-12-25 10:00:00',
      mes: '<content>开头<internal_note>隐藏元信息</internal_note>尾声</content>',
      swipeId: 0,
      swipes: const [
        '<content>开头<internal_note>隐藏元信息</internal_note>尾声</content>',
      ],
      raw: {
        'name': 'Alice',
        'is_user': false,
        'send_date': '2026-12-25 10:00:00',
        'mes': '<content>开头<internal_note>隐藏元信息</internal_note>尾声</content>',
        'swipe_id': 0,
        'swipes': [
          '<content>开头<internal_note>隐藏元信息</internal_note>尾声</content>',
        ],
      },
    ),
  ];
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  String reason = 'condition',
}) async {
  for (var i = 0; i < 250; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (condition()) return;
  }
  fail('等待超时：$reason');
}

void main() {
  setUpAll(sqfliteFfiInit);

  test('额外隐藏标签按服务器+账号隔离持久化，非法值不覆盖，空值清除', () async {
    final db = _KvDb();
    final alice = ProviderContainer.test(
      overrides: [
        appDbProvider.overrideWithValue(db),
        initialSessionProvider.overrideWithValue(_stored('alice')),
      ],
    );
    alice.listen(readerHiddenTagsProvider, (_, _) {});
    await _settle();
    expect(alice.read(readerHiddenTagsProvider), isEmpty);

    expect(
      await alice
          .read(readerHiddenTagsProvider.notifier)
          .setTags('Internal_Note, meta_rule；internal_note'),
      isTrue,
    );
    final key = readerHiddenTagsKvKey(_base);
    expect(alice.read(readerHiddenTagsProvider), [
      'internal_note',
      'meta_rule',
    ]);
    expect(db.rows['alice|$key']!.value, ['internal_note', 'meta_rule']);

    expect(
      await alice.read(readerHiddenTagsProvider.notifier).setTags('content'),
      isFalse,
    );
    expect(alice.read(readerHiddenTagsProvider), [
      'internal_note',
      'meta_rule',
    ]);

    // 同一服务器的另一账号有独立偏好；新会话先读自己的行。
    db.rows['bob|$key'] = (value: ['bob_note'], fetchedAt: 1);
    final bob = ProviderContainer.test(
      overrides: [
        appDbProvider.overrideWithValue(db),
        initialSessionProvider.overrideWithValue(_stored('bob')),
      ],
    );
    bob.listen(readerHiddenTagsProvider, (_, _) {});
    await _settle();
    expect(bob.read(readerHiddenTagsProvider), ['bob_note']);
    expect(alice.read(readerHiddenTagsProvider), [
      'internal_note',
      'meta_rule',
    ]);

    // 新容器从数据库恢复 alice 的值；清空后持久化为 []。
    final aliceReloaded = ProviderContainer.test(
      overrides: [
        appDbProvider.overrideWithValue(db),
        initialSessionProvider.overrideWithValue(_stored('alice')),
      ],
    );
    aliceReloaded.listen(readerHiddenTagsProvider, (_, _) {});
    await _settle();
    expect(aliceReloaded.read(readerHiddenTagsProvider), [
      'internal_note',
      'meta_rule',
    ]);
    expect(
      await aliceReloaded.read(readerHiddenTagsProvider.notifier).setTags(''),
      isTrue,
    );
    expect(aliceReloaded.read(readerHiddenTagsProvider), isEmpty);
    expect(db.rows['alice|$key']!.value, isEmpty);
  });

  testWidgets('设置页真实入口保存额外隐藏标签并校验非法输入', (tester) async {
    final db = _KvDb();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDbProvider.overrideWithValue(db),
          initialSessionProvider.overrideWithValue(_stored('alice')),
        ],
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pump();
    final tile = find.byKey(const ValueKey('settings-hidden-tags'));
    await tester.scrollUntilVisible(
      tile,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text('额外隐藏标签'), findsWidgets);

    await tester.enterText(
      find.byKey(const ValueKey('hidden-tags-field')),
      'content',
    );
    await tester.tap(find.text('保存'));
    await tester.pump();
    expect(find.textContaining('标签无效'), findsOneWidget);
    expect(db.rows['alice|${readerHiddenTagsKvKey(_base)}'], isNull);

    await tester.enterText(
      find.byKey(const ValueKey('hidden-tags-field')),
      'Internal_Note, meta_rule',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(db.rows['alice|${readerHiddenTagsKvKey(_base)}']!.value, [
      'internal_note',
      'meta_rule',
    ]);
    expect(find.text('已隐藏：internal_note, meta_rule'), findsOneWidget);
  });

  testWidgets('真实 ReaderPage：切换额外隐藏标签后正文与搜索缓存即时更新', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;
    final tempDir = Directory.systemTemp.createTempSync('stgo-hidden-tags-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _FakeClient();
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );
    final container = ProviderContainer(
      overrides: [
        repositoryProvider.overrideWithValue(repo),
        syncCoordinatorProvider.overrideWithValue(coordinator),
      ],
    );
    try {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: ReaderPage(avatar: 'alice.png', chat: 'chat1'),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () =>
            find.textContaining('开头', findRichText: true).evaluate().isNotEmpty,
        reason: '首屏快照',
      );
      expect(
        find.textContaining('隐藏元信息', findRichText: true),
        findsOneWidget,
        reason: '未配置额外隐藏时旧行为保留未知标签内文本',
      );

      await container
          .read(readerHiddenTagsProvider.notifier)
          .setTags('internal_note');
      await _pumpUntil(
        tester,
        () =>
            find
                .textContaining('尾声', findRichText: true)
                .evaluate()
                .isNotEmpty &&
            find.textContaining('隐藏元信息', findRichText: true).evaluate().isEmpty,
        reason: '设置隐藏标签后正文与缓存刷新',
      );
      expect(find.textContaining('开头', findRichText: true), findsWidgets);
      expect(find.textContaining('尾声', findRichText: true), findsWidgets);

      await container.read(readerHiddenTagsProvider.notifier).reset();
      await _pumpUntil(
        tester,
        () => find
            .textContaining('隐藏元信息', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '恢复默认后正文重新显示',
      );
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      container.dispose();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });
}
