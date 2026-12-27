import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
import 'package:st_go/features/reader/chat_image.dart';
import 'package:st_go/features/reader/reader_page.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

final Uint8List _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

const String _imagePath = '/user/images/2026/alice-secret.png';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.root, {this.documentsGate, this.documentsDelay});
  final String root;
  final Completer<void>? documentsGate;
  final Duration? documentsDelay;

  @override
  Future<String?> getTemporaryPath() async => root;

  @override
  Future<String?> getApplicationDocumentsPath() async {
    final gate = documentsGate;
    if (gate != null) await gate.future;
    final delay = documentsDelay;
    if (delay != null) await Future<void>.delayed(delay);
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

  @override
  Future<Uint8List?> fetchChatImage(
    String path, {
    ChatImageRequest? request,
  }) async {
    return Uint8List.fromList(_pngBytes);
  }
}

ChatMessage _textFloor(int index, String text) {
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

ChatMessage _imageFloor(int index, String text, {required String path}) {
  final prompt = '<bbi_image prompt="猫">HIDDEN_PROMPT</bbi_image>';
  final mes = '<content>$text$prompt</content>';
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
      'extra': {
        'bbiImage': {
          '0': {
            '猫': [
              {
                'status': 'ready',
                'path': path,
                'prompt': prompt,
                'slotSeq': 0,
                'createdAt': 1,
              },
            ],
          },
        },
      },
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

List<File> _savedImages(Directory root) {
  final dir = Directory('${root.path}${Platform.pathSeparator}chat_images');
  if (!dir.existsSync()) return const <File>[];
  return dir.listSync(recursive: true).whereType<File>().toList();
}

Future<void> _openViewer(WidgetTester tester) async {
  await _pumpUntil(
    tester,
    () => find
        .byKey(const ValueKey('chat-image-bytes-0-0-$_imagePath'))
        .evaluate()
        .isNotEmpty,
    reason: 'Alice 配图加载',
  );
  await tester.tap(find.byKey(const ValueKey('chat-image-0-0-$_imagePath')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
  expect(find.byTooltip('保存图片'), findsOneWidget);
}

Future<void> _tapSaveIfStillOpen(WidgetTester tester) async {
  // 修复前查看器不会自动关闭：真实点击“保存图片”，验证旧账号配图会落盘。
  final button = find.ancestor(
    of: find.byTooltip('保存图片'),
    matching: find.byType(IconButton),
  );
  if (button.evaluate().isEmpty) return;
  // 修复后撤销中的查看器按钮已禁用；此时不应对退场动画里的按钮派发点击。
  if (tester.widget<IconButton>(button.first).onPressed == null) return;
  await tester.tap(button.first);
  await tester.pump();
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 30));
  }
}

/// 真实文件 I/O 不受 Flutter 测试假时钟推进，必须用真实耗时截止等待结果。
/// 固定轮询次数在慢磁盘或高负载机器上会把仍在保存/收尾的请求误判为完成。
Future<void> _pumpUntilReal(
  WidgetTester tester,
  bool Function() condition, {
  required String reason,
  Duration timeout = const Duration(seconds: 15),
  Duration step = const Duration(milliseconds: 20),
}) async {
  final stopwatch = Stopwatch()..start();
  while (true) {
    await tester.runAsync(() => Future<void>.delayed(step));
    await tester.pump(step);
    if (condition()) return;
    if (stopwatch.elapsed >= timeout) {
      fail('等待“$reason”超时（${timeout.inMilliseconds}ms）');
    }
  }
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
  Duration? documentsDelay,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  databaseFactory = databaseFactoryFfiNoIsolate;

  final tempDir = Directory.systemTemp.createTempSync(
    'stgo-image-viewer-session-',
  );
  final previousPathProvider = PathProviderPlatform.instance;
  PathProviderPlatform.instance = _FakePathProvider(
    tempDir.path,
    documentsGate: documentsGate,
    documentsDelay: documentsDelay,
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
        // Windows 上失败用例刚写完的文件句柄可能尚未释放；重试清理，保留原始断言。
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 250)),
        );
        try {
          tempDir.deleteSync(recursive: true);
        } on FileSystemException {
          // 系统临时目录由系统清理。
        }
      }
    }
  }
}

void main() {
  setUpAll(sqfliteFfiInit);

  testWidgets('全屏查看配图时切换账号，旧账号查看器自动关闭且不得保存配图', (tester) async {
    await _withReader(
      tester,
      aliceMessages: [_imageFloor(0, 'Alice 的私密配图正文', path: _imagePath)],
      bobMessages: [_textFloor(0, 'Bob 的普通正文')],
      body: (session, alice, bob, tempDir) async {
        await _openViewer(tester);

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
        await _tapSaveIfStillOpen(tester);

        expect(_savedImages(tempDir), isEmpty, reason: '切账号后旧账号配图不得写入本机文档目录');
        await _pumpUntil(
          tester,
          () => find.byTooltip('保存图片').evaluate().isEmpty,
          reason: '切账号后旧账号配图查看器必须自动关闭',
        );
        expect(find.textContaining('已保存图片'), findsNothing);
      },
    );
  });

  testWidgets('全屏查看配图时注销，旧账号配图查看器关闭且不得落盘', (tester) async {
    await _withReader(
      tester,
      aliceMessages: [_imageFloor(0, 'Alice 的私密配图正文', path: _imagePath)],
      bobMessages: const [],
      body: (session, alice, bob, tempDir) async {
        await _openViewer(tester);

        session.switchTo(const SessionState());
        await tester.pump();
        await _tapSaveIfStillOpen(tester);

        expect(_savedImages(tempDir), isEmpty, reason: '注销后旧账号配图不得写入本机文档目录');
        await _pumpUntil(
          tester,
          () => find.byTooltip('保存图片').evaluate().isEmpty,
          reason: '注销后旧账号配图查看器必须关闭',
        );
        expect(find.textContaining('已保存图片'), findsNothing);
      },
    );
  });

  testWidgets('配图查看器首帧建立前门控已失效，不得保留旧账号查看器', (tester) async {
    final invalidation = ValueNotifier<int>(0);
    addTearDown(invalidation.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: IconButton(
                tooltip: '打开配图',
                onPressed: () {
                  unawaited(
                    showChatImageViewer(
                      context,
                      bytes: _pngBytes,
                      path: _imagePath,
                      canSave: () => false,
                      invalidation: invalidation,
                    ),
                  );
                },
                icon: const Icon(Icons.image),
              ),
            ),
          ),
        ),
      ),
    );
    // 会话变化通知早于查看器 State 挂载：注册监听器时不会重放旧通知，
    // 但 canSave 已失效，首帧仍必须自行撤销，不能只禁用保存按钮。
    invalidation.value++;
    await tester.tap(find.byTooltip('打开配图'));
    await tester.pump();
    await _pumpUntil(
      tester,
      () => find.byTooltip('保存图片').evaluate().isEmpty,
      reason: '门控已失效时首次挂载的查看器不得保留',
    );
  });

  testWidgets('读取保存目录期间注销，迟到保存不得落盘且查看器收尾关闭', (tester) async {
    final gate = Completer<void>();
    await _withReader(
      tester,
      aliceMessages: [_imageFloor(0, 'Alice 的私密配图正文', path: _imagePath)],
      bobMessages: const [],
      documentsGate: gate,
      body: (session, alice, bob, tempDir) async {
        await _openViewer(tester);

        await tester.tap(find.byTooltip('保存图片'));
        await tester.pump();
        session.switchTo(const SessionState());
        await tester.pump();
        gate.complete();
        await tester.pump();
        await _pumpUntilReal(
          tester,
          () => find.byTooltip('保存图片').evaluate().isEmpty,
          reason: '注销后在途保存收尾并关闭旧查看器',
        );

        expect(_savedImages(tempDir), isEmpty, reason: '保存进行中注销后不得写出旧账号配图');
        expect(find.byTooltip('保存图片'), findsNothing, reason: '在途保存收尾后旧查看器必须关闭');
        expect(find.textContaining('已保存图片'), findsNothing);
      },
    );
  });

  testWidgets('慢存储目录等待超过固定轮询窗口时仍等待保存成功', (tester) async {
    await _withReader(
      tester,
      aliceMessages: [_imageFloor(0, 'Alice 的私密配图正文', path: _imagePath)],
      bobMessages: const [],
      documentsDelay: const Duration(milliseconds: 1200),
      body: (session, alice, bob, tempDir) async {
        await _openViewer(tester);

        await tester.tap(find.byTooltip('保存图片'));
        await tester.pump();
        await _pumpUntilReal(
          tester,
          () =>
              _savedImages(tempDir).isNotEmpty &&
              find.textContaining('已保存图片：').evaluate().isNotEmpty,
          reason: '慢存储目录保存完成并提示路径',
        );

        final files = _savedImages(tempDir);
        expect(files, hasLength(1), reason: '存储目录晚到时不能提前判定保存失败或丢失');
        expect(files.single.uri.pathSegments.last, 'alice-secret.png');
        expect(files.single.readAsBytesSync(), _pngBytes);
        expect(find.textContaining('已保存图片：'), findsOneWidget);
      },
    );
  });

  testWidgets('改名落盘后才注销，真实保存入口撤销旧账号新文件且不提示成功', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync(
      'stgo-image-viewer-post-rename-',
    );
    final previousPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    addTearDown(() {
      PathProviderPlatform.instance = previousPathProvider;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    // 会话在改名落盘前一直有效；最终图片一出现就模拟收到注销通知。
    // 旧实现改名后不再复核，会把旧账号的图片留在磁盘上。
    var invalidated = false;
    bool stillAllowed() {
      if (invalidated) return false;
      final finalFiles = _savedImages(
        tempDir,
      ).where((file) => !file.uri.pathSegments.last.startsWith('.stgo-save-'));
      if (finalFiles.isNotEmpty) {
        invalidated = true;
        return false;
      }
      return true;
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: IconButton(
                tooltip: '打开配图',
                onPressed: () {
                  unawaited(
                    showChatImageViewer(
                      context,
                      bytes: _pngBytes,
                      path: _imagePath,
                      canSave: stillAllowed,
                    ),
                  );
                },
                icon: const Icon(Icons.image),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('打开配图'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byTooltip('保存图片'), findsOneWidget);

    await tester.tap(find.byTooltip('保存图片'));
    await tester.pump();
    expect(
      find.descendant(
        of: find.byTooltip('保存图片'),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
      reason: '保存已开始，先确认按钮处于忙碌状态再等待收尾',
    );
    await _pumpUntilReal(
      tester,
      () => find
          .descendant(
            of: find.byTooltip('保存图片'),
            matching: find.byType(CircularProgressIndicator),
          )
          .evaluate()
          .isEmpty,
      reason: '改名后撤销完成、在途保存退出忙碌状态',
    );

    expect(_savedImages(tempDir), isEmpty, reason: '改名落盘后才发现会话失效，旧账号的新图片必须被撤销');
    expect(find.textContaining('已保存图片'), findsNothing);
  });

  testWidgets('同一会话仍可正常保存配图并提示路径', (tester) async {
    await _withReader(
      tester,
      aliceMessages: [_imageFloor(0, 'Alice 的私密配图正文', path: _imagePath)],
      bobMessages: const [],
      body: (session, alice, bob, tempDir) async {
        await _openViewer(tester);

        await tester.tap(find.byTooltip('保存图片'));
        await tester.pump();
        await _pumpUntilReal(
          tester,
          () =>
              _savedImages(tempDir).isNotEmpty &&
              find.textContaining('已保存图片：').evaluate().isNotEmpty,
          reason: '同一会话配图保存完成并提示路径',
        );

        final files = _savedImages(tempDir);
        expect(files, hasLength(1));
        expect(files.single.uri.pathSegments.last, 'alice-secret.png');
        expect(files.single.readAsBytesSync(), _pngBytes);
        expect(find.textContaining('已保存图片：'), findsOneWidget);
      },
    );
  });
}
