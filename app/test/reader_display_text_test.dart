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

class _DisplayTextClient extends SillyTavernClient {
  _DisplayTextClient(this.messages) : super(baseUrl: 'http://127.0.0.1:1');

  List<ChatMessage> messages;
  String version = 'v1';
  int enqueueCalls = 0;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async =>
      RemoteObserve(
        epoch: 'ep-1',
        serverVersion: '0.1.22',
        recoveryProtocol: 2,
        tagProtocol: 2,
        online: true,
        workerPresence: 'fresh',
        ready: true,
        chatVersion: version,
      );

  @override
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) async => messages;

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
    throw StateError('显示层回归不应触发写请求');
  }

  @override
  Future<Map<String, Object?>> settingsGet() async => const {};
}

ChatMessage _displayFloor(String? displayText) {
  const swipes = ['<content>原文一</content>', '<content>原文二</content>'];
  const sendDate = '2026-12-28 20:00:00';
  final extra = <String, Object?>{'display_text': ?displayText};
  return ChatMessage(
    index: 1,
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
      'extra': extra,
    },
  );
}

ChatMessage _userFloor() => ChatMessage(
  index: 0,
  name: '我',
  isUser: true,
  sendDate: '2026-12-28 19:59:59',
  mes: '<content>用户消息</content>',
  swipeId: 0,
  swipes: const ['<content>用户消息</content>'],
  raw: const {
    'name': '我',
    'is_user': true,
    'send_date': '2026-12-28 19:59:59',
    'mes': '<content>用户消息</content>',
    'swipe_id': 0,
    'swipes': ['<content>用户消息</content>'],
  },
);

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  required String reason,
  int maxPumps = 280,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (condition()) return;
  }
  fail('等待超时：$reason');
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  testWidgets('当前 swipe 的 display_text 自动展示并可更新，原文保留给编辑与只读候选', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-display-text-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _DisplayTextClient([
      _userFloor(),
      _displayFloor('<content>译文一</content>'),
    ]);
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
        () => rendered('译文一').evaluate().isNotEmpty,
        reason: '当前 swipe 的 display_text 展示',
      );
      expect(
        find.descendant(of: floor(1), matching: rendered('译文一')),
        findsOneWidget,
      );
      expect(rendered('原文一'), findsNothing);

      // 本地只读浏览另一 swipe：不能借用当前 swipe 的 display_text。
      final next = find.descendant(
        of: floor(1),
        matching: find.byTooltip('下一版（只读）'),
      );
      expect(next, findsOneWidget);
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: floor(1), matching: rendered('原文二')),
        findsOneWidget,
      );
      expect(rendered('译文一'), findsNothing);

      final previous = find.descendant(
        of: floor(1),
        matching: find.byTooltip('上一版（只读）'),
      );
      await tester.tap(previous);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: floor(1), matching: rendered('译文一')),
        findsOneWidget,
      );

      // 电脑更新 extra.display_text 后，快照应自动刷新显示，不依赖手动刷新。
      client.messages = [_userFloor(), _displayFloor('<content>译文二</content>')];
      client.version = 'v2';
      await _pumpUntil(
        tester,
        () => rendered('译文二').evaluate().isNotEmpty,
        reason: 'display_text 随快照免刷新更新',
      );
      expect(
        find.descendant(of: floor(1), matching: rendered('译文二')),
        findsOneWidget,
      );
      expect(rendered('译文一'), findsNothing);

      // 搜索与渲染共用同一显示文档：能搜到译文，不能搜到被显示层替换的原文。
      await tester.tap(find.byTooltip('搜索消息'));
      await tester.pumpAndSettle();
      final searchField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '搜索消息…',
      );
      expect(searchField, findsOneWidget);
      await tester.enterText(searchField, '译文二');
      await tester.pump();
      expect(find.textContaining('译文二'), findsWidgets);
      await tester.enterText(searchField, '原文一');
      await tester.pump();
      expect(find.text('本地快照里没有找到这个词'), findsOneWidget);
      await tester.tap(find.byTooltip('搜索消息'));
      await tester.pumpAndSettle();

      // 编辑入口仍取原始 mes，不能把展示文本写回原文。
      await tester.longPress(rendered('译文二').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      final field = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(field, findsOneWidget);
      expect(
        tester.widget<TextField>(field).controller?.text,
        '<content>原文一</content>',
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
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
