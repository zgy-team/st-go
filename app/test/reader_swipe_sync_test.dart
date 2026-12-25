import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/core/sync_coordinator.dart';
import 'package:st_go/features/reader/reader_page.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

/// 每楼用固定发送时间作为稳定标识；刷新后只允许 index 随删除前移到新值。
const _sendDates = <String, String>{
  'A': '2026-12-25 10:00:00',
  'B': '2026-12-25 10:00:01',
  'C': '2026-12-25 10:00:02',
  'D': '2026-12-25 10:00:03',
};

ChatMessage _floor(String label, int index) {
  final swipes = [
    '<content>$label-v1</content>',
    '<content>$label-v2</content>',
    '<content>$label-v3</content>',
  ];
  final sendDate = _sendDates[label]!;
  return ChatMessage(
    index: index,
    name: 'Alice',
    isUser: false,
    sendDate: sendDate,
    mes: swipes[0],
    swipeId: 0,
    swipes: swipes,
    raw: {
      'name': 'Alice',
      'is_user': false,
      'send_date': sendDate,
      'mes': swipes[0],
      'swipe_id': 0,
      'swipes': swipes,
    },
  );
}

List<ChatMessage> _buildSnapshot(List<String> labels) => [
  for (var i = 0; i < labels.length; i++) _floor(labels[i], i),
];

class _SwipeSyncClient extends SillyTavernClient {
  _SwipeSyncClient() : super(baseUrl: 'http://127.0.0.1:1');

  String version = 'v1';
  List<String> labels = const ['A', 'B', 'C', 'D'];
  int enqueueCalls = 0;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async =>
      RemoteObserve(
        epoch: 'ep-1',
        serverVersion: '0.1.22',
        online: true,
        workerPresence: 'fresh',
        ready: true,
        chatVersion: version,
      );

  @override
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) async => _buildSnapshot(labels);

  @override
  Future<RemoteJob> remoteEnqueue({
    required RemoteTarget target,
    required String epoch,
    required String requestId,
    required String action,
    String? text,
    FloorRef? ref,
    RemoteTarget? destination,
  }) async {
    enqueueCalls++;
    throw StateError('只读 swipe 不应触发远端写请求');
  }
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  String reason = 'condition',
  Duration step = const Duration(milliseconds: 20),
  int maxPumps = 250,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    await tester.pump(step);
    if (condition()) return;
  }
  fail('等待超时：$reason');
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  testWidgets('电脑删除前楼后，只读 swipe 视图跟随原楼而不错位到下一楼', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-reader-swipe-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _SwipeSyncClient();
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    Finder floor(int index) => find.byKey(ValueKey('reader-floor-$index'));
    Finder rendered(String text) =>
        find.textContaining(text, findRichText: true);

    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            repositoryProvider.overrideWithValue(repo),
            syncCoordinatorProvider.overrideWithValue(coordinator),
          ],
          child: const MaterialApp(
            home: ReaderPage(avatar: 'alice.png', chat: 'chat1'),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () =>
            rendered('A-v1').evaluate().isNotEmpty &&
            rendered('B-v1').evaluate().isNotEmpty &&
            rendered('C-v1').evaluate().isNotEmpty,
        reason: '首屏四楼快照',
      );

      // 用户真实点按二楼 B 的只读“下一版”；仅改本地显示，不发写请求。
      final nextB = find.descendant(
        of: floor(1),
        matching: find.byTooltip('下一版（只读）'),
      );
      expect(nextB, findsOneWidget);
      await tester.tap(nextB);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: floor(1), matching: find.text('2/3')),
        findsOneWidget,
      );
      expect(rendered('B-v2'), findsWidgets);
      expect(client.enqueueCalls, 0);

      // 电脑端删除一楼 A；快照把 B/C/D 下标前移为 0/1/2。
      client.labels = const ['B', 'C', 'D'];
      client.version = 'v2';
      await _pumpUntil(
        tester,
        () =>
            rendered('A-v1').evaluate().isEmpty &&
            floor(0).evaluate().isNotEmpty,
        reason: '删除前楼后的自动快照',
      );
      await tester.pump(const Duration(milliseconds: 80));

      expect(
        find.descendant(of: floor(0), matching: rendered('B-v2')),
        findsOneWidget,
        reason: '同一楼 B 的只读选择应随楼层前移保留，而不是退回默认版本',
      );
      expect(
        find.descendant(of: floor(0), matching: find.text('2/3')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: floor(1), matching: rendered('C-v1')),
        findsOneWidget,
        reason: '下一楼 C 不应继承 B 的只读选择',
      );
      expect(rendered('C-v2'), findsNothing);
      expect(
        find.descendant(of: floor(1), matching: find.text('1/3')),
        findsOneWidget,
      );
      expect(client.enqueueCalls, 0);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });
}
