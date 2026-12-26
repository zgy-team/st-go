import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_client/st_client.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/repository.dart';
import 'package:st_go/core/sync_coordinator.dart';
import 'package:st_go/features/reader/reader_page.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.root);
  final String root;

  @override
  Future<String?> getTemporaryPath() async => root;

  @override
  Future<String?> getApplicationDocumentsPath() async => root;
}

class _SwitchSession extends SessionNotifier {
  _SwitchSession(this._initial);

  final SessionState _initial;

  @override
  SessionState build() => _initial;

  void switchTo(SessionState next) => state = next;
}

class _FakeClient extends SillyTavernClient {
  _FakeClient(this.messages) : super(baseUrl: 'https://st.test');

  final List<ChatMessage> messages;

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
  }) async {
    return messages;
  }
}

ChatMessage _floor(int index, String text) {
  final mes = '<content>$text</content>';
  return ChatMessage(
    index: index,
    name: 'Alice',
    isUser: false,
    sendDate: '2026-12-25 10:0$index:00',
    mes: mes,
    swipeId: 0,
    swipes: [mes],
    raw: {
      'name': 'Alice',
      'is_user': false,
      'send_date': '2026-12-25 10:0$index:00',
      'mes': mes,
      'swipe_id': 0,
      'swipes': [mes],
    },
  );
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

Future<void> _openJumpDialog(WidgetTester tester) async {
  await tester.tap(find.byTooltip('跳转到楼层'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
  expect(find.text('跳转到楼层'), findsOneWidget);
  expect(find.text('共 2 楼'), findsOneWidget);
}

Future<void> _withReader(
  WidgetTester tester, {
  required List<ChatMessage> aliceMessages,
  required List<ChatMessage> bobMessages,
  required Future<void> Function(
    _SwitchSession session,
    _FakeClient alice,
    _FakeClient bob,
  )
  body,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  databaseFactory = databaseFactoryFfiNoIsolate;

  final tempDir = Directory.systemTemp.createTempSync('stgo-jump-session-');
  final previousPathProvider = PathProviderPlatform.instance;
  PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
  late AppDb db;
  await tester.runAsync(() async {
    db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
  });
  final alice = _FakeClient(aliceMessages);
  final bob = _FakeClient(bobMessages);
  final session = _SwitchSession(
    SessionState(client: alice, baseUrl: 'https://st.test', handle: 'alice'),
  );
  try {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDbProvider.overrideWithValue(db),
          sessionProvider.overrideWith(() => session),
          repositoryProvider.overrideWith((ref) {
            final s = ref.watch(sessionProvider);
            final client = s.client;
            if (client == null) return null;
            return StRepository(
              client: client,
              db: ref.watch(appDbProvider),
              account: s.handle!,
            );
          }),
          syncCoordinatorProvider.overrideWith((ref) {
            final repo = ref.watch(repositoryProvider);
            if (repo == null) return null;
            final coordinator = SyncCoordinator(
              repo: repo,
              idleInterval: const Duration(milliseconds: 25),
              backgroundInterval: const Duration(milliseconds: 20),
              queuePollInterval: const Duration(milliseconds: 15),
              repliedPollInterval: const Duration(milliseconds: 15),
            );
            ref.onDispose(coordinator.dispose);
            return coordinator;
          }),
        ],
        child: const MaterialApp(
          home: ReaderPage(avatar: 'alice.png', chat: 'chat1'),
        ),
      ),
    );
    await body(session, alice, bob);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    PathProviderPlatform.instance = previousPathProvider;
    alice.close();
    bob.close();
    await tester.runAsync(db.close);
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } on FileSystemException {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 250)),
        );
        try {
          tempDir.deleteSync(recursive: true);
        } on FileSystemException {
          // 系统临时目录由系统清理，保留原始失败断言。
        }
      }
    }
  }
}

bool _floorHighlighted(WidgetTester tester, int index) {
  final finder = find.byKey(ValueKey('reader-floor-$index'));
  expect(finder, findsOneWidget);
  final tile = tester.widget(finder);
  return (tile as dynamic).highlight as bool;
}

void main() {
  setUpAll(sqfliteFfiInit);

  testWidgets('跳转楼层弹窗停留时切换账号，弹窗撤销且确认不会定位新账号聊天', (tester) async {
    await _withReader(
      tester,
      aliceMessages: [_floor(0, 'Alice 的第 1 楼'), _floor(1, 'Alice 的第 2 楼')],
      bobMessages: [_floor(0, 'Bob 的第 1 楼'), _floor(1, 'Bob 的第 2 楼')],
      body: (session, alice, bob) async {
        await _pumpUntil(
          tester,
          () => find
              .textContaining('Alice 的第 1 楼', findRichText: true)
              .evaluate()
              .isNotEmpty,
          reason: 'Alice 首屏快照',
        );
        await _openJumpDialog(tester);

        session.switchTo(
          SessionState(client: bob, baseUrl: 'https://st.test', handle: 'bob'),
        );
        await _pumpUntil(
          tester,
          () => find
              .textContaining('Bob 的第 1 楼', findRichText: true)
              .evaluate()
              .isNotEmpty,
          reason: '切换账号后显示 Bob 的聊天',
        );
        await tester.pump(const Duration(milliseconds: 300));

        // 修复前弹窗仍在：真实输入 2 并确认，会把旧账号弹窗的楼层号
        // 施加到新账号聊天并高亮 Bob 的第 2 楼。
        if (find.text('跳转到楼层').evaluate().isNotEmpty) {
          await tester.enterText(
            find.byKey(const ValueKey('jump-floor-input')),
            '2',
          );
          await tester.tap(find.byKey(const ValueKey('jump-floor-confirm')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        }

        expect(
          _floorHighlighted(tester, 1),
          isFalse,
          reason: '切账号后旧弹窗确认不得在新账号聊天里定位楼层',
        );
        expect(find.text('跳转到楼层'), findsNothing, reason: '切账号后旧账号的跳转弹窗必须自动关闭');
      },
    );
  });

  testWidgets('跳转楼层弹窗停留时注销，弹窗自动关闭且不残留旧状态', (tester) async {
    await _withReader(
      tester,
      aliceMessages: [_floor(0, 'Alice 的第 1 楼'), _floor(1, 'Alice 的第 2 楼')],
      bobMessages: const [],
      body: (session, alice, bob) async {
        await _pumpUntil(
          tester,
          () => find
              .textContaining('Alice 的第 1 楼', findRichText: true)
              .evaluate()
              .isNotEmpty,
          reason: 'Alice 首屏快照',
        );
        await _openJumpDialog(tester);

        session.switchTo(const SessionState());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('跳转到楼层'), findsNothing, reason: '注销后旧账号的跳转弹窗必须自动关闭');
        expect(find.byKey(const ValueKey('jump-floor-input')), findsNothing);
      },
    );
  });

  testWidgets('同一会话内跳转楼层弹窗仍可正常定位并高亮', (tester) async {
    await _withReader(
      tester,
      aliceMessages: [_floor(0, 'Alice 的第 1 楼'), _floor(1, 'Alice 的第 2 楼')],
      bobMessages: const [],
      body: (session, alice, bob) async {
        await _pumpUntil(
          tester,
          () => find
              .textContaining('Alice 的第 1 楼', findRichText: true)
              .evaluate()
              .isNotEmpty,
          reason: 'Alice 首屏快照',
        );
        await _openJumpDialog(tester);

        await tester.enterText(
          find.byKey(const ValueKey('jump-floor-input')),
          '2',
        );
        await tester.tap(find.byKey(const ValueKey('jump-floor-confirm')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('跳转到楼层'), findsNothing);
        expect(_floorHighlighted(tester, 1), isTrue);
      },
    );
  });
}
