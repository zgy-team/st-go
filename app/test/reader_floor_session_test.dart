import 'dart:io';

import 'package:flutter/services.dart';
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
  int observeCalls = 0;
  int chatCalls = 0;
  int enqueueCalls = 0;
  String? enqueuedAction;
  String? enqueuedText;
  FloorRef? enqueuedRef;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async {
    observeCalls++;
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
    chatCalls++;
    return messages;
  }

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
    enqueuedAction = action;
    enqueuedText = text;
    enqueuedRef = ref;
    return RemoteJob(
      id: requestId,
      action: action,
      state: RemoteJobStates.queued,
      created: 1,
      updated: 1,
    );
  }
}

ChatMessage _assistantFloor(
  int index,
  String text, {
  String sendDate = '2026-12-25 10:00:00',
}) {
  final mes = '<content>$text</content>';
  return ChatMessage(
    index: index,
    name: 'Alice',
    isUser: false,
    sendDate: sendDate,
    mes: mes,
    swipeId: 0,
    swipes: [mes],
    raw: {
      'name': 'Alice',
      'is_user': false,
      'send_date': sendDate,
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

  final tempDir = Directory.systemTemp.createTempSync('stgo-floor-session-');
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
    alice.close();
    bob.close();
    await tester.runAsync(db.close);
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  }
}

void main() {
  setUpAll(sqfliteFfiInit);

  testWidgets('楼层操作菜单打开期间切换账号，不得把旧账号正文复制到剪贴板', (tester) async {
    final copied = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            final args = (call.arguments as Map).cast<String, dynamic>();
            final text = args['text'];
            if (text is String) copied.add(text);
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await _withReader(
      tester,
      aliceMessages: [_assistantFloor(0, 'Alice 的私密正文')],
      bobMessages: [_assistantFloor(0, 'Bob 的正文')],
      body: (session, alice, bob) async {
        await _pumpUntil(
          tester,
          () => find
              .textContaining('Alice 的私密正文', findRichText: true)
              .evaluate()
              .isNotEmpty,
          reason: 'Alice 首屏快照',
        );
        await tester.longPress(
          find.textContaining('Alice 的私密正文', findRichText: true).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('复制正文'), findsOneWidget);

        session.switchTo(
          SessionState(client: bob, baseUrl: 'https://st.test', handle: 'bob'),
        );
        await _pumpUntil(
          tester,
          () => find
              .textContaining('Bob 的正文', findRichText: true)
              .evaluate()
              .isNotEmpty,
          reason: '切换账号后显示 Bob 的快照',
        );
        expect(find.text('复制正文'), findsOneWidget);

        await tester.tap(find.text('复制正文'));
        await tester.pumpAndSettle();

        expect(copied, isEmpty, reason: '旧账号菜单里的复制不能带走旧账号正文');
        expect(find.textContaining('已复制第 1 楼正文'), findsNothing);
        expect(alice.enqueueCalls, 0);
        expect(bob.enqueueCalls, 0);
      },
    );
  });

  testWidgets('编辑弹窗打开期间切换账号，旧编辑不得发送给新账号的同楼层', (tester) async {
    await _withReader(
      tester,
      aliceMessages: [_assistantFloor(0, 'Alice 的旧账号正文')],
      bobMessages: [
        _assistantFloor(0, 'Bob 的新账号正文'),
        _assistantFloor(1, 'Bob 专属回复', sendDate: '2026-12-25 10:00:01'),
      ],
      body: (session, alice, bob) async {
        await _pumpUntil(
          tester,
          () => find
              .textContaining('Alice 的旧账号正文', findRichText: true)
              .evaluate()
              .isNotEmpty,
          reason: 'Alice 首屏快照',
        );
        await tester.longPress(
          find.textContaining('Alice 的旧账号正文', findRichText: true).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('编辑'));
        await tester.pumpAndSettle();
        expect(find.text('编辑这一楼'), findsOneWidget);

        session.switchTo(
          SessionState(client: bob, baseUrl: 'https://st.test', handle: 'bob'),
        );
        await _pumpUntil(
          tester,
          () => find
              .textContaining('Bob 专属回复', findRichText: true)
              .evaluate()
              .isNotEmpty,
          reason: '切换账号后显示 Bob 的快照',
        );
        expect(find.text('编辑这一楼'), findsNothing, reason: '账号切换后旧账号的编辑弹窗必须自动退场');
        expect(find.byKey(const ValueKey('edit-floor-input')), findsNothing);
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Alice 的旧账号正文', findRichText: true),
          findsNothing,
          reason: '旧账号正文不得继续停留在可复制的输入框中',
        );

        expect(bob.enqueueCalls, 0, reason: '旧账号弹窗里的编辑不能发给新账号');
        expect(alice.enqueueCalls, 0);
        expect(bob.enqueuedText, isNull);
      },
    );
  });

  testWidgets('编辑弹窗打开期间退出登录，旧正文立即从界面移除', (tester) async {
    await _withReader(
      tester,
      aliceMessages: [_assistantFloor(0, 'Alice 的私密编辑内容')],
      bobMessages: const [],
      body: (session, alice, bob) async {
        await _pumpUntil(
          tester,
          () => find
              .textContaining('Alice 的私密编辑内容', findRichText: true)
              .evaluate()
              .isNotEmpty,
          reason: 'Alice 首屏快照',
        );
        await tester.longPress(
          find.textContaining('Alice 的私密编辑内容', findRichText: true).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('编辑'));
        await tester.pumpAndSettle();
        expect(find.text('编辑这一楼'), findsOneWidget);
        expect(find.byKey(const ValueKey('edit-floor-input')), findsOneWidget);

        session.switchTo(const SessionState());
        await _pumpUntil(
          tester,
          () => find.byType(CircularProgressIndicator).evaluate().isNotEmpty,
          reason: '退出登录后回到未登录占位，不再展示旧聊天',
        );
        expect(find.text('编辑这一楼'), findsNothing, reason: '退出登录后旧账号的编辑弹窗必须自动退场');
        expect(find.byKey(const ValueKey('edit-floor-input')), findsNothing);
        expect(
          find.textContaining('Alice 的私密编辑内容', findRichText: true),
          findsNothing,
          reason: '未登录占位期间不得保留可复制的旧账号正文',
        );
        // 未登录占位里的进度指示器会持续动画，不能等待 settle；给退场动画
        // 留足时间即可，此时旧弹窗必须已经不在树中。
        await tester.pump(const Duration(milliseconds: 300));
        expect(alice.enqueueCalls, 0);
        expect(bob.enqueueCalls, 0);
      },
    );
  });

  testWidgets('同一账号编辑仍正常入队到当前账号', (tester) async {
    await _withReader(
      tester,
      aliceMessages: [_assistantFloor(0, '同一账号正文')],
      bobMessages: const [],
      body: (session, alice, bob) async {
        await _pumpUntil(
          tester,
          () => find
              .textContaining('同一账号正文', findRichText: true)
              .evaluate()
              .isNotEmpty,
          reason: 'Alice 首屏快照',
        );
        await tester.longPress(
          find.textContaining('同一账号正文', findRichText: true).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('编辑'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('edit-floor-input')),
          '正常编辑内容',
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('edit-floor-submit')));
        await _pumpUntil(
          tester,
          () => alice.enqueueCalls == 1,
          reason: '当前账号编辑入队',
        );
        expect(alice.enqueuedAction, RemoteActions.edit);
        expect(alice.enqueuedText, '正常编辑内容');
        expect(alice.enqueuedRef, isNotNull);
        expect(bob.enqueueCalls, 0);
      },
    );
  });
}
