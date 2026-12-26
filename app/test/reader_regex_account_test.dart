import 'dart:async';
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
import 'package:st_go/features/reader/chat_image.dart';
import 'package:st_go/features/reader/reader_page.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:st_render_assets/st_render_assets.dart';

class _RegexFakeClient extends SillyTavernClient {
  _RegexFakeClient({required this.messages})
    : super(baseUrl: 'https://st.test');

  final List<ChatMessage> messages;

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
}

/// 保持真实仓库与缓存读取，只把显示正则配置的加载挂起或失败，模拟真实
/// 账号切换时 settings 请求尚未返回、或请求失败但有旧 AsyncValue 的情形。
class _GatedRegexRepository extends StRepository {
  _GatedRegexRepository({
    required super.client,
    required super.db,
    required super.account,
    required this.config,
    this.gate,
    this.failLoad = false,
  });

  final DisplayRegexConfig config;
  Completer<DisplayRegexConfig>? gate;
  bool failLoad;
  int loadCalls = 0;

  @override
  Future<DisplayRegexConfig> loadDisplayRegexConfig() async {
    loadCalls++;
    final pending = gate;
    if (pending != null) return pending.future;
    if (failLoad) throw StateError('settings unavailable');
    return config;
  }
}

class _SwitchableSession extends SessionNotifier {
  void setSession(SessionState next) => state = next;
}

final _activeRepoProvider =
    NotifierProvider<_ActiveRepoNotifier, StRepository?>(
      _ActiveRepoNotifier.new,
    );

class _ActiveRepoNotifier extends Notifier<StRepository?> {
  @override
  StRepository? build() => null;

  void select(StRepository? repo) => state = repo;
}

final _activeCoordinatorProvider =
    NotifierProvider<_ActiveCoordinatorNotifier, SyncCoordinator?>(
      _ActiveCoordinatorNotifier.new,
    );

class _ActiveCoordinatorNotifier extends Notifier<SyncCoordinator?> {
  @override
  SyncCoordinator? build() => null;

  void select(SyncCoordinator? coordinator) => state = coordinator;
}

ChatMessage _msg(int index, bool isUser, String mes) => ChatMessage(
  index: index,
  name: isUser ? 'You' : 'Alice',
  isUser: isUser,
  sendDate: '2026-12-25 10:00:$index',
  mes: mes,
  swipeId: 0,
  swipes: [mes],
  raw: {
    'name': isUser ? 'You' : 'Alice',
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
  required String reason,
  int maxPumps = 300,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (condition()) return;
  }
  fail('等待超时：$reason');
}

const _aliceOnlyRule = DisplayRegexConfig(
  scripts: [
    DisplayRegexScript(
      id: 'alice-only',
      name: 'alice-only',
      findRegex: '/B正文/g',
      replaceString: 'A规则误改',
      placement: [regexPlacementAiOutput],
      markdownOnly: true,
    ),
  ],
);

const _bobRule = DisplayRegexConfig(
  scripts: [
    DisplayRegexScript(
      id: 'bob-only',
      name: 'bob-only',
      findRegex: '/B正文/g',
      replaceString: 'B自己的规则',
      placement: [regexPlacementAiOutput],
      markdownOnly: true,
    ),
  ],
);

Future<void> _switchAccountScenario(
  WidgetTester tester, {
  required bool settingsFail,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  databaseFactory = databaseFactoryFfiNoIsolate;

  final tempDir = Directory.systemTemp.createTempSync('stgo-regex-account-');
  late AppDb db;
  await tester.runAsync(() async {
    db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
  });
  final clientA = _RegexFakeClient(
    messages: [_msg(0, false, '<content>A正文</content>')],
  );
  final clientB = _RegexFakeClient(
    messages: [_msg(0, false, '<content>B正文</content>')],
  );
  final repoA = _GatedRegexRepository(
    client: clientA,
    db: db,
    account: 'alice',
    config: _aliceOnlyRule,
  );
  final gateB = settingsFail ? null : Completer<DisplayRegexConfig>();
  final repoB = _GatedRegexRepository(
    client: clientB,
    db: db,
    account: 'bob',
    config: _bobRule,
    gate: gateB,
    failLoad: settingsFail,
  );
  final coordinatorA = SyncCoordinator(
    repo: repoA,
    idleInterval: const Duration(milliseconds: 25),
    backgroundInterval: const Duration(milliseconds: 20),
    queuePollInterval: const Duration(milliseconds: 15),
    repliedPollInterval: const Duration(milliseconds: 15),
  );
  final coordinatorB = SyncCoordinator(
    repo: repoB,
    idleInterval: const Duration(milliseconds: 25),
    backgroundInterval: const Duration(milliseconds: 20),
    queuePollInterval: const Duration(milliseconds: 15),
    repliedPollInterval: const Duration(milliseconds: 15),
  );
  final imageCache = ChatImageCache(
    scope: 'test',
    fetch: clientA.fetchChatImage,
  );
  final container = ProviderContainer(
    overrides: [
      appDbProvider.overrideWithValue(db),
      initialSessionProvider.overrideWithValue(
        StoredSession(
          baseUrl: 'https://st.test',
          handle: 'alice',
          client: {'baseUrl': 'https://st.test'},
        ),
      ),
      sessionProvider.overrideWith(_SwitchableSession.new),
      repositoryProvider.overrideWith((ref) => ref.watch(_activeRepoProvider)),
      syncCoordinatorProvider.overrideWith(
        (ref) => ref.watch(_activeCoordinatorProvider),
      ),
      chatImageCacheProvider.overrideWithValue(imageCache),
    ],
  );
  container.read(_activeRepoProvider.notifier).select(repoA);
  container.read(_activeCoordinatorProvider.notifier).select(coordinatorA);
  final sessionClientB = SillyTavernClient(baseUrl: 'https://st.test');

  try {
    await tester.runAsync(() async {
      await db.saveSnapshot(repoA.baseUrl, 'alice', 'alice.png', 'chat1', [
        _msg(0, false, '<content>A正文</content>'),
      ]);
      await db.saveSnapshot(repoB.baseUrl, 'bob', 'alice.png', 'chat1', [
        _msg(0, false, '<content>B正文</content>'),
      ]);
    });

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
          find.textContaining('A正文', findRichText: true).evaluate().isNotEmpty,
      reason: 'alice 正文',
    );
    expect(repoA.loadCalls, greaterThanOrEqualTo(1));
    expect(find.textContaining('A规则误改', findRichText: true), findsNothing);

    (container.read(sessionProvider.notifier) as _SwitchableSession).setSession(
      SessionState(
        client: sessionClientB,
        baseUrl: 'https://st.test',
        handle: 'bob',
      ),
    );
    container.read(_activeRepoProvider.notifier).select(repoB);
    container.read(_activeCoordinatorProvider.notifier).select(coordinatorB);
    await tester.pump();
    await _pumpUntil(
      tester,
      () =>
          find
              .textContaining('A规则误改', findRichText: true)
              .evaluate()
              .isNotEmpty ||
          find.textContaining('B正文', findRichText: true).evaluate().isNotEmpty,
      reason: 'bob 缓存正文',
    );
    expect(repoB.loadCalls, greaterThanOrEqualTo(1));
    if (!settingsFail) {
      expect(gateB!.isCompleted, isFalse, reason: 'bob 的 settings 仍在加载');
    }
    expect(
      find.textContaining('A规则误改', findRichText: true),
      findsNothing,
      reason: 'bob 的 settings 未成功返回前不得套用 alice 的显示正则',
    );
    expect(
      find.textContaining('B正文', findRichText: true),
      findsWidgets,
      reason: 'bob 应显示自己的正文',
    );

    if (!settingsFail) {
      gateB!.complete(_bobRule);
    }
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.textContaining('A规则误改', findRichText: true), findsNothing);
    if (!settingsFail) {
      expect(find.textContaining('B自己的规则', findRichText: true), findsWidgets);
    } else {
      expect(find.textContaining('B正文', findRichText: true), findsWidgets);
    }
  } finally {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    container.dispose();
    coordinatorA.dispose();
    coordinatorB.dispose();
    imageCache.dispose();
    sessionClientB.close();
    clientA.close();
    clientB.close();
    await tester.runAsync(() => db.close());
    tempDir.deleteSync(recursive: true);
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  testWidgets('切到新账号后显示正则加载中不得沿用上一账号的规则', (tester) async {
    await _switchAccountScenario(tester, settingsFail: false);
  });

  testWidgets('切到新账号后显示正则加载失败也不得沿用上一账号的规则', (tester) async {
    await _switchAccountScenario(tester, settingsFail: true);
  });
}
