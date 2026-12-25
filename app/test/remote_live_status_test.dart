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
import 'package:st_go/features/remote/remote_page.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

const _target = RemoteTarget(avatar: 'alice.png', chat: 'chat1');

class _FakeClient extends SillyTavernClient {
  _FakeClient() : super(baseUrl: 'http://127.0.0.1:1');

  Future<RemoteObserve> Function(RemoteTarget target)? onObserve;
  Future<List<ChatMessage>> Function(String avatar, String chat)? onChat;
  int observeCalls = 0;
  int chatCalls = 0;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async {
    observeCalls++;
    final f = onObserve;
    if (f == null) return _obs();
    return f(target);
  }

  @override
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) async {
    chatCalls++;
    final f = onChat;
    if (f == null) return _msgs(const ['默认']);
    return f(avatar, chat);
  }
}

RemoteObserve _obs({bool online = true, bool ready = true}) => RemoteObserve(
  epoch: 'ep-1',
  serverVersion: '0.1.22',
  online: online,
  workerPresence: 'fresh',
  ready: ready,
  chatVersion: 'v1',
);

List<ChatMessage> _msgs(List<String> texts) => [
  for (var i = 0; i < texts.length; i++)
    ChatMessage(
      index: i,
      name: 'Alice',
      isUser: false,
      sendDate: '2026-12-25 10:00:$i',
      mes: texts[i],
      swipeId: 0,
      swipes: [texts[i]],
      raw: {
        'name': 'Alice',
        'is_user': false,
        'send_date': '2026-12-25 10:00:$i',
        'mes': texts[i],
        'swipe_id': 0,
        'swipes': [texts[i]],
      },
    ),
];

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

  testWidgets('电脑页自动刷新状态，被路由盖住暂停轮询，返回立即刷新', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    databaseFactory = databaseFactoryFfiNoIsolate;

    final tempDir = Directory.systemTemp.createTempSync('stgo-remote-live-');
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
    var online = true;
    var ready = true;
    client.onObserve = (_) async => _obs(online: online, ready: ready);
    client.onChat = (_, _) async => _msgs(const ['初始文字']);

    final container = ProviderContainer(
      overrides: [
        repositoryProvider.overrideWithValue(repo),
        syncCoordinatorProvider.overrideWithValue(coordinator),
      ],
    );
    container.read(remoteTargetProvider.notifier).select(_target);
    final navKey = GlobalKey<NavigatorState>();

    try {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            navigatorKey: navKey,
            navigatorObservers: [remoteRouteObserver],
            home: const RemotePage(),
          ),
        ),
      );

      await _pumpUntil(
        tester,
        () => find.text('电脑已就绪').evaluate().isNotEmpty,
        reason: '首次观察后显示就绪',
      );
      expect(find.text('目标：chat1'), findsOneWidget);
      expect(find.textContaining('自动刷新（任务中更快）'), findsOneWidget);
      expect(client.observeCalls, greaterThanOrEqualTo(1));
      expect(find.byTooltip('刷新'), findsOneWidget);

      // 电脑端状态变化后不需要手动刷新：协调器按空闲间隔自动 observe 并推给页面。
      final callsBeforeChange = client.observeCalls;
      online = false;
      ready = false;
      await _pumpUntil(
        tester,
        () => find.text('电脑页面没接单').evaluate().isNotEmpty,
        reason: '自动观察到电脑离线',
      );
      expect(client.observeCalls, greaterThan(callsBeforeChange));

      // 新路由盖住电脑页：空闲轮询停止，不继续消耗流量。
      navKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Center(child: Text('覆盖页'))),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('覆盖页'), findsOneWidget);
      final callsWhenCovered = client.observeCalls;
      await tester.pump(const Duration(milliseconds: 180));
      expect(client.observeCalls, callsWhenCovered, reason: '电脑页被盖住后不得继续空闲轮询');

      // 被盖住期间电脑恢复；返回时立即刷新到最新状态，无需点刷新。
      online = true;
      ready = true;
      navKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await _pumpUntil(
        tester,
        () => find.text('电脑已就绪').evaluate().isNotEmpty,
        reason: '返回电脑页立即刷新为最新状态',
      );
      expect(client.observeCalls, greaterThan(callsWhenCovered));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      coordinator.dispose();
      client.close();
      await tester.runAsync(() => db.close());
      tempDir.deleteSync(recursive: true);
    }
  });
}
