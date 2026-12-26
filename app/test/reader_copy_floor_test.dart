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

class _FakeClient extends SillyTavernClient {
  _FakeClient() : super(baseUrl: 'http://127.0.0.1:1');

  int observeCalls = 0;
  int enqueueCalls = 0;
  String chatVersion = 'v1';
  String firstBody = '<content>第一版正文\n原始 **Markdown**</content>';
  bool extraFloor = false;

  @override
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async {
    observeCalls++;
    return RemoteObserve(
      epoch: 'ep-1',
      serverVersion: '0.1.22',
      online: true,
      workerPresence: 'fresh',
      ready: true,
      tagProtocol: 2,
      tagStatus: 'ready',
      chatVersion: chatVersion,
    );
  }

  @override
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) async {
    final swipes = [firstBody, '<content>第二版正文</content>'];
    return [
      ChatMessage(
        index: 0,
        name: 'Alice',
        isUser: false,
        sendDate: '2026-12-25 10:00:00',
        mes: swipes.first,
        swipeId: 0,
        swipes: swipes,
        raw: {
          'name': 'Alice',
          'is_user': false,
          'send_date': '2026-12-25 10:00:00',
          'mes': swipes.first,
          'swipe_id': 0,
          'swipes': swipes,
        },
      ),
      if (extraFloor)
        ChatMessage(
          index: 1,
          name: 'Alice',
          isUser: false,
          sendDate: '2026-12-25 10:00:01',
          mes: '<content>电脑端追加的新正文</content>',
          swipeId: 0,
          swipes: const ['<content>电脑端追加的新正文</content>'],
          raw: const {
            'name': 'Alice',
            'is_user': false,
            'send_date': '2026-12-25 10:00:01',
            'mes': '<content>电脑端追加的新正文</content>',
            'swipe_id': 0,
            'swipes': ['<content>电脑端追加的新正文</content>'],
          },
        ),
    ];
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
    throw StateError('copy 不应发起远端请求');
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

Future<void> _withReader(
  WidgetTester tester,
  _FakeClient client,
  Future<void> Function() body,
) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  databaseFactory = databaseFactoryFfiNoIsolate;

  final tempDir = Directory.systemTemp.createTempSync('stgo-reader-copy-');
  late AppDb db;
  await tester.runAsync(() async {
    db = await AppDb.open(path: p.join(tempDir.path, 'state.db'));
  });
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
      () => find
          .textContaining('第一版正文', findRichText: true)
          .evaluate()
          .isNotEmpty,
      reason: '首屏快照',
    );
    await body();
  } finally {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    coordinator.dispose();
    client.close();
    await tester.runAsync(() => db.close());
    tempDir.deleteSync(recursive: true);
  }
}

Future<void> _openMenuAndCopy(WidgetTester tester, String visibleText) async {
  await tester.longPress(
    find.textContaining(visibleText, findRichText: true).first,
  );
  await tester.pumpAndSettle();
  expect(find.text('复制正文'), findsOneWidget);
  await tester.tap(find.text('复制正文'));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  testWidgets('长按楼层复制正文：复制当前 swipe 原始正文，关闭弹层且不发远端请求', (tester) async {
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
    final client = _FakeClient();
    await _withReader(tester, client, () async {
      await _openMenuAndCopy(tester, '第一版正文');
      expect(copied, ['<content>第一版正文\n原始 **Markdown**</content>']);
      expect(find.text('已复制第 1 楼正文'), findsOneWidget);
      expect(find.text('复制正文'), findsNothing);
      expect(client.enqueueCalls, 0);

      expect(find.text('复制失败，请重试'), findsNothing);

      // 切到只读的下一版：复制的是当前显示的 swipe，而不是旧正文。
      await tester.tap(find.byTooltip('下一版（只读）'));
      await tester.pumpAndSettle();
      expect(find.textContaining('第二版正文', findRichText: true), findsWidgets);
      await _openMenuAndCopy(tester, '第二版正文');
      expect(copied.last, '<content>第二版正文</content>');
      expect(client.enqueueCalls, 0);
    });
  });

  testWidgets('剪贴板失败：提示重试，不崩溃也不触发写操作', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            throw PlatformException(code: 'clipboard-denied');
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final client = _FakeClient();
    await _withReader(tester, client, () async {
      await _openMenuAndCopy(tester, '第一版正文');
      expect(find.text('复制失败，请重试'), findsOneWidget);
      expect(find.text('复制正文'), findsNothing);
      expect(client.enqueueCalls, 0);
    });
  });

  testWidgets('楼层菜单打开期间正文被电脑端改写：不得把旧快照正文复制到剪贴板', (tester) async {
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
    final client = _FakeClient();
    await _withReader(tester, client, () async {
      await tester.longPress(
        find.textContaining('第一版正文', findRichText: true).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('复制正文'), findsOneWidget);

      client.chatVersion = 'v2';
      client.firstBody = '<content>电脑端改写后的正文</content>';
      await _pumpUntil(
        tester,
        () => find
            .textContaining('电脑端改写后的正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '菜单打开期间自动同步新正文',
      );
      expect(find.text('复制正文'), findsOneWidget);

      await tester.tap(find.text('复制正文'));
      await tester.pumpAndSettle();
      expect(copied, isEmpty, reason: '菜单保存的旧正文已经过期，不能复制到剪贴板');
      expect(find.text('这一楼已经变了，请重新选择'), findsOneWidget);
      expect(find.textContaining('已复制第 1 楼正文'), findsNothing);
      expect(client.enqueueCalls, 0);
    });
  });

  testWidgets('楼层菜单打开期间仅追加新楼层：未变化的原楼层仍可复制', (tester) async {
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
    final client = _FakeClient();
    await _withReader(tester, client, () async {
      await tester.longPress(
        find.textContaining('第一版正文', findRichText: true).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('复制正文'), findsOneWidget);

      client.chatVersion = 'v2';
      client.extraFloor = true;
      await _pumpUntil(
        tester,
        () => find
            .textContaining('电脑端追加的新正文', findRichText: true)
            .evaluate()
            .isNotEmpty,
        reason: '菜单打开期间自动同步追加楼层',
      );
      await tester.tap(find.text('复制正文'));
      await tester.pumpAndSettle();
      expect(copied, ['<content>第一版正文\n原始 **Markdown**</content>']);
      expect(find.text('已复制第 1 楼正文'), findsOneWidget);
      expect(client.enqueueCalls, 0);
    });
  });

  testWidgets('只读切换 swipe：写操作入口禁用并说明原因，复制仍取当前显示版本；切回原文恢复', (tester) async {
    const readOnlyHint = '当前查看的是只读版本，切回原文版本后才能操作';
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
    final client = _FakeClient();
    await _withReader(tester, client, () async {
      ListTile tileOf(String label) => tester.widget<ListTile>(
        find
            .ancestor(of: find.text(label), matching: find.byType(ListTile))
            .first,
      );

      await tester.tap(find.byTooltip('下一版（只读）'));
      await tester.pumpAndSettle();
      expect(find.textContaining('第二版正文', findRichText: true), findsWidgets);
      await tester.longPress(
        find.textContaining('第二版正文', findRichText: true).first,
      );
      await tester.pumpAndSettle();
      expect(tileOf('复制正文').enabled, isTrue);
      for (final label in ['编辑', '删除', '重 roll', '柏宝绘 tag']) {
        final tile = tileOf(label);
        expect(tile.enabled, isFalse, reason: '只读 swipe 不应启用 $label');
        expect(tile.onTap, isNull, reason: '只读 swipe 的 $label 不得可点');
      }
      expect(find.text(readOnlyHint), findsNWidgets(4));
      await tester.tap(find.text('复制正文'));
      await tester.pumpAndSettle();
      expect(copied, ['<content>第二版正文</content>']);
      expect(client.enqueueCalls, 0);

      await tester.tap(find.byTooltip('上一版（只读）'));
      await tester.pumpAndSettle();
      expect(find.textContaining('第一版正文', findRichText: true), findsWidgets);
      await tester.longPress(
        find.textContaining('第一版正文', findRichText: true).first,
      );
      await tester.pumpAndSettle();
      for (final label in ['编辑', '删除', '重 roll', '柏宝绘 tag']) {
        expect(
          tileOf(label).enabled,
          isTrue,
          reason: '切回服务器当前 swipe 后应恢复 $label',
        );
      }
      expect(find.text(readOnlyHint), findsNothing);
      expect(client.enqueueCalls, 0);
    });
  });
}
