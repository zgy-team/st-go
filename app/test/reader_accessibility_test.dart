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
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

class _A11yFakeClient extends SillyTavernClient {
  _A11yFakeClient() : super(baseUrl: 'https://st.test');

  List<ChatMessage> messages = const [];

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async =>
      RemoteObserve(
        epoch: 'ep-1',
        serverVersion: '0.1.22',
        online: true,
        workerPresence: 'fresh',
        ready: true,
        jobs: const [],
        chatVersion: 'v1',
      );

  @override
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) async => messages;

  @override
  Future<Map<String, Object?>> settingsGet() async => const {};
}

ChatMessage _msg(int index, bool isUser, String name, String mes) =>
    ChatMessage(
      index: index,
      name: name,
      isUser: isUser,
      sendDate: '2026-12-25 10:00:$index',
      mes: mes,
      swipeId: 0,
      swipes: [mes],
      raw: {
        'name': name,
        'is_user': isUser,
        'send_date': '2026-12-25 10:00:$index',
        'mes': mes,
        'swipe_id': 0,
        'swipes': [mes],
      },
    );

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  String reason = 'condition',
}) async {
  for (var i = 0; i < 300; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (condition()) return;
  }
  fail('等待超时：$reason');
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  testWidgets('320dp 大字体：阅读器正文、操作面板均不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-a11y-');
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
    });
    final client = _A11yFakeClient()
      ..messages = [
        _msg(0, true, '一个非常非常长的用户名用来验证标题不会被挤压溢出', '用户消息正文'),
        _msg(
          1,
          false,
          '一个非常非常长的角色名用来验证单行标题省略',
          '<content>助手回复正文，包含足够长的内容以验证 320dp 与 200% 字体缩放时的换行。</content>',
        ),
      ];
    final repo = StRepository(client: client, db: db, account: 'alice');
    final coordinator = SyncCoordinator(
      repo: repo,
      idleInterval: const Duration(milliseconds: 25),
      backgroundInterval: const Duration(milliseconds: 20),
      queuePollInterval: const Duration(milliseconds: 15),
      repliedPollInterval: const Duration(milliseconds: 15),
    );

    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDbProvider.overrideWithValue(db),
            repositoryProvider.overrideWithValue(repo),
            syncCoordinatorProvider.overrideWithValue(coordinator),
            initialSessionProvider.overrideWithValue(
              const StoredSession(
                baseUrl: 'https://st.test',
                handle: 'alice',
                client: {'baseUrl': 'https://st.test'},
              ),
            ),
          ],
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: const ReaderPage(avatar: 'alice.png', chat: 'chat1'),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .textContaining('助手回复正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '首屏正文',
      );
      expect(tester.takeException(), isNull, reason: '正文页面在 320dp/2x 不应溢出');

      await tester.longPress(
        find.textContaining('助手回复正文', findRichText: true).first,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '操作面板在 320dp/2x 不应溢出');
      expect(find.text('编辑'), findsOneWidget);
      expect(find.text('删除'), findsOneWidget);
      expect(find.text('重 roll'), findsOneWidget);

      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '编辑对话框在 320dp/2x 不应溢出');
      expect(find.text('编辑这一楼'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();

      await tester.longPress(
        find.textContaining('助手回复正文', findRichText: true).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '删除确认在 320dp/2x 不应溢出');
      expect(find.text('删除这一楼？'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 底部输入栏的楼层跳转入口、弹窗与跳转后的页面在 320dp/2x 下不溢出。
      await tester.tap(find.byTooltip('跳转到楼层'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '楼层跳转弹窗在 320dp/2x 不应溢出');
      expect(find.text('跳转到楼层'), findsOneWidget);
      final jumpInput = find.byKey(const ValueKey('jump-floor-input'));
      expect(jumpInput, findsOneWidget);
      await tester.enterText(jumpInput, '2');
      await tester.tap(find.byKey(const ValueKey('jump-floor-confirm')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '跳转到 2 楼后 320dp/2x 不应溢出');
      expect(find.text('跳转到楼层'), findsNothing);
      final readerState = tester.state(find.byType(ReaderPage)) as dynamic;
      // 两条短楼在 320dp 视口可同时可见，跳到末楼后首可见下标仍可能是 0；
      // 这里验证跳转已执行且目标楼可见、高亮，页面无溢出异常。
      expect(readerState.debugFirstVisibleFloor, isNotNull);
      final target = find.byKey(const ValueKey('reader-floor-1'));
      expect(target, findsOneWidget);
      expect((tester.widget(target) as dynamic).highlight, isTrue);
      expect(tester.takeException(), isNull);
    } finally {
      coordinator.dispose();
      await db.close();
      tempDir.deleteSync(recursive: true);
    }
  });
}
