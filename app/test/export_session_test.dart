import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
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
  _FakePathProvider(this.root, {this.documentsGate});
  final String root;
  final Completer<void>? documentsGate;

  @override
  Future<String?> getTemporaryPath() async => root;

  @override
  Future<String?> getApplicationDocumentsPath() async {
    final gate = documentsGate;
    if (gate != null) await gate.future;
    return root;
  }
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
  int observeCalls = 0;
  int chatCalls = 0;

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
}

ChatMessage _assistantFloor(int index, String text) {
  final mes = '<content>$text</content>';
  return ChatMessage(
    index: index,
    name: 'Alice',
    isUser: false,
    sendDate: '2026-12-25 10:00:00',
    mes: mes,
    swipeId: 0,
    swipes: [mes],
    raw: {
      'name': 'Alice',
      'is_user': false,
      'send_date': '2026-12-25 10:00:00',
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

List<String> _mockClipboard() {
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
  return copied;
}

Future<void> _openExportDialog(WidgetTester tester, String visibleText) async {
  await _pumpUntil(
    tester,
    () => find
        .textContaining(visibleText, findRichText: true)
        .evaluate()
        .isNotEmpty,
    reason: 'Alice 首屏快照',
  );
  await tester.tap(find.byTooltip('导出'));
  await tester.pumpAndSettle();
  expect(find.text('导出聊天'), findsOneWidget);
  await tester.tap(find.text('我确认这份内容可以离开手机'));
  await tester.pumpAndSettle();
}

Future<void> _withReader(
  WidgetTester tester, {
  required List<ChatMessage> aliceMessages,
  required List<ChatMessage> bobMessages,
  required Future<void> Function(
    _SwitchSession session,
    _FakeClient alice,
    _FakeClient bob,
    Directory tempDir,
  )
  body,
  Completer<void>? documentsGate,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  databaseFactory = databaseFactoryFfiNoIsolate;

  final tempDir = Directory.systemTemp.createTempSync('stgo-export-session-');
  final previousPathProvider = PathProviderPlatform.instance;
  PathProviderPlatform.instance = _FakePathProvider(
    tempDir.path,
    documentsGate: documentsGate,
  );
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
    await body(session, alice, bob, tempDir);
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
        // Windows 上失败用例刚写完的文件句柄可能尚未释放；等待后重试，
        // 清不掉临时目录也不能覆盖测试本身的断言结果。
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

void main() {
  setUpAll(sqfliteFfiInit);

  testWidgets('导出弹窗停留时切换账号，自动关闭且旧账号正文不得进入剪贴板', (tester) async {
    final copied = _mockClipboard();
    await _withReader(
      tester,
      aliceMessages: [_assistantFloor(0, 'Alice 的绝密正文')],
      bobMessages: [_assistantFloor(0, 'Bob 的普通正文')],
      body: (session, alice, bob, tempDir) async {
        await _openExportDialog(tester, 'Alice 的绝密正文');

        session.switchTo(
          SessionState(client: bob, baseUrl: 'https://st.test', handle: 'bob'),
        );
        await _pumpUntil(
          tester,
          () => find
              .textContaining('Bob 的普通正文', findRichText: true)
              .evaluate()
              .isNotEmpty,
          reason: '切换账号后显示 Bob 的快照',
        );
        await tester.pump(const Duration(milliseconds: 250));

        // 修复前弹窗仍在：真实点击旧弹窗的“复制”，以捕获旧账号正文外泄。
        if (find.text('导出聊天').evaluate().isNotEmpty) {
          await tester.tap(find.widgetWithText(TextButton, '复制'));
          await tester.pump(const Duration(milliseconds: 300));
        }
        expect(copied, isEmpty, reason: '切账号后旧账号完整聊天正文不得进入剪贴板');
        expect(find.text('导出聊天'), findsNothing, reason: '切账号后旧账号导出弹窗必须自动关闭');
        expect(find.textContaining('已复制'), findsNothing);
      },
    );
  });

  testWidgets('导出弹窗停留时注销，自动关闭且旧账号聊天不得写入导出文件', (tester) async {
    await _withReader(
      tester,
      aliceMessages: [_assistantFloor(0, 'Alice 的绝密正文')],
      bobMessages: const [],
      body: (session, alice, bob, tempDir) async {
        await _openExportDialog(tester, 'Alice 的绝密正文');

        session.switchTo(const SessionState());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // 修复前弹窗仍在：真实点击“导出到文件”，证明旧账号正文被落盘。
        if (find.text('导出聊天').evaluate().isNotEmpty) {
          await tester.tap(find.widgetWithText(FilledButton, '导出到文件'));
          final exports = Directory('${tempDir.path}/exports');
          for (var i = 0; i < 20; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 50)),
            );
            await tester.pump();
            if (exports.existsSync() && exports.listSync().isNotEmpty) break;
          }
        }
        final exports = Directory('${tempDir.path}/exports');
        final files = exports.existsSync()
            ? exports.listSync().whereType<File>().toList()
            : const <File>[];
        expect(files, isEmpty, reason: '注销后旧账号聊天不得导出到本机文件');
        expect(find.text('导出聊天'), findsNothing);
      },
    );
  });

  testWidgets('同一会话勾选确认后仍可正常复制导出内容', (tester) async {
    final copied = _mockClipboard();
    await _withReader(
      tester,
      aliceMessages: [_assistantFloor(0, 'Alice 的正常导出正文')],
      bobMessages: const [],
      body: (session, alice, bob, tempDir) async {
        await _openExportDialog(tester, 'Alice 的正常导出正文');

        await tester.tap(find.widgetWithText(TextButton, '复制'));
        for (var i = 0; i < 20 && copied.isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 300));
        expect(copied, hasLength(1));
        expect(copied.single, contains('Alice 的正常导出正文'));
        expect(find.textContaining('已复制'), findsOneWidget);
      },
    );
  });

  testWidgets('读取导出目录期间注销，不落盘且自动关闭弹窗', (tester) async {
    final gate = Completer<void>();
    await _withReader(
      tester,
      aliceMessages: [_assistantFloor(0, 'Alice 的绝密正文')],
      bobMessages: const [],
      documentsGate: gate,
      body: (session, alice, bob, tempDir) async {
        await _openExportDialog(tester, 'Alice 的绝密正文');

        await tester.tap(find.widgetWithText(FilledButton, '导出到文件'));
        await tester.pump();
        session.switchTo(const SessionState());
        await tester.pump();
        // 目录读取尚未返回时保留弹窗等待操作收尾，不能让写文件在注销后继续。
        expect(find.text('导出聊天'), findsOneWidget);
        gate.complete();
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await _pumpUntil(
          tester,
          () => find.text('导出聊天').evaluate().isEmpty,
          reason: '在途导出收尾后弹窗关闭',
        );

        final exports = Directory('${tempDir.path}/exports');
        expect(exports.existsSync(), isFalse, reason: '注销后不得创建导出目录或写入文件');
        expect(find.text('导出聊天'), findsNothing, reason: '在途操作发现会话失效后必须收尾关闭');
      },
    );
  });
}
