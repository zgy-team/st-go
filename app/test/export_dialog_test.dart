import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:st_go/features/reader/export.dart';
import 'package:st_go/features/reader/export_sheet.dart';
import 'package:st_protocol/st_protocol.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.root, {this.delay = Duration.zero});
  final String root;
  final Duration delay;

  @override
  Future<String?> getTemporaryPath() async {
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    return root;
  }

  @override
  Future<String?> getApplicationDocumentsPath() async => root;
}

/// 等待真实的异步文件/分享回调完成，同时推进 Widget 测试时钟与动画。
Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() ready, {
  required String reason,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!ready()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('$reason（等待超过 ${timeout.inSeconds}s）');
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.pump();
}

void main() {
  late Directory tmp;
  late List<ChatMessage> messages;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('stgo_export_test');
    PathProviderPlatform.instance = _FakePathProvider(tmp.path);
    messages = [
      const ChatMessage(
        index: 0,
        name: 'Alice',
        isUser: false,
        sendDate: '2025-12-24 12:00:00',
        mes: '你好',
        swipeId: 0,
      ),
    ];
  });

  tearDown(() async {
    for (var attempt = 0; attempt < 20 && tmp.existsSync(); attempt++) {
      try {
        await tmp.delete(recursive: true);
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  testWidgets('未勾选确认时 复制/分享/导出 都被禁用，勾选后分享回调拿到文件', (tester) async {
    String? sharedPath;
    String? sharedName;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () => showExportDialog(
                  ctx,
                  characterName: 'Alice',
                  messages: messages,
                  shareFile: (p, n) async {
                    sharedPath = p;
                    sharedName = n;
                  },
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    final shareButton = find.widgetWithText(FilledButton, '分享');
    expect(shareButton, findsOneWidget);
    expect(tester.widget<FilledButton>(shareButton).onPressed, isNull);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '复制'))
          .onPressed,
      isNull,
    );

    await tester.tap(find.text('我确认这份内容可以离开手机'));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(shareButton).onPressed, isNotNull);

    await tester.tap(shareButton);
    await tester.pump();
    await _pumpUntil(tester, () => sharedPath != null, reason: '等待第一次分享写出完成');
    expect(sharedPath, isNotNull);
    expect(sharedName, endsWith('.md'));
    expect(File(sharedPath!).readAsStringSync(), contains('你好'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('导出聊天'), findsNothing);
  });

  testWidgets('临时目录响应慢时仍等待分享结果并安全关闭', (tester) async {
    PathProviderPlatform.instance = _FakePathProvider(
      tmp.path,
      delay: const Duration(milliseconds: 700),
    );
    String? sharedPath;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () => showExportDialog(
                  ctx,
                  characterName: 'Alice',
                  messages: messages,
                  shareFile: (path, name) async {
                    sharedPath = path;
                  },
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我确认这份内容可以离开手机'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '分享'));
    await tester.pump();
    await _pumpUntil(
      tester,
      () => sharedPath != null,
      reason: '临时目录延迟时仍等待分享写出完成',
    );
    expect(sharedPath, isNotNull);
    final exported = File(sharedPath!).readAsStringSync();
    expect(exported, contains('你好'));
    await _pumpUntil(
      tester,
      () => find.text('导出聊天').evaluate().isEmpty,
      reason: '临时目录延迟时仍等待弹窗自动关闭',
    );
    expect(find.text('导出聊天'), findsNothing);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('已交给系统分享'), findsOneWidget);
  });

  testWidgets('复制失败时留在弹窗并显示错误，重试成功后关闭并提示', (tester) async {
    var calls = 0;
    var shouldFail = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            calls++;
            if (shouldFail) {
              throw PlatformException(
                code: 'clipboard-unavailable',
                message: 'denied',
              );
            }
            return null;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () => showExportDialog(
                  ctx,
                  characterName: 'Alice',
                  messages: messages,
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我确认这份内容可以离开手机'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(TextButton, '复制'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(calls, 1);
    expect(tester.takeException(), isNull);
    expect(find.textContaining('复制失败：'), findsOneWidget);
    expect(find.text('导出聊天'), findsOneWidget);
    final copyButton = tester.widget<TextButton>(
      find.widgetWithText(TextButton, '复制'),
    );
    expect(copyButton.onPressed, isNotNull);

    shouldFail = false;
    await tester.tap(find.widgetWithText(TextButton, '复制'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, 2);
    expect(find.text('导出聊天'), findsNothing);
    expect(find.textContaining('已复制 MD（1 楼）'), findsOneWidget);
  });

  testWidgets('复制在途时禁用重复提交并阻止关闭，完成后提示', (tester) async {
    final gate = Completer<void>();
    var calls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            calls++;
            await gate.future;
            return null;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () => showExportDialog(
                  ctx,
                  characterName: 'Alice',
                  messages: messages,
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我确认这份内容可以离开手机'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(TextButton, '复制'));
    await tester.pump();
    expect(calls, 1);
    final copyButton = tester.widget<TextButton>(
      find.widgetWithText(TextButton, '复制'),
    );
    expect(copyButton.onPressed, isNull);
    // 重复点击不能再次写剪贴板。
    await tester.tap(
      find.widgetWithText(TextButton, '复制'),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(calls, 1);
    // 复制在途时点遮罩不能关闭弹窗，避免丢失结果反馈。
    await tester.tapAt(const Offset(5, 5));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('导出聊天'), findsOneWidget);

    gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('导出聊天'), findsNothing);
    expect(find.textContaining('已复制 MD（1 楼）'), findsOneWidget);
  });

  testWidgets('分享在途时阻止遮罩关闭，完成后关闭并提示', (tester) async {
    final gate = Completer<void>();
    String? sharedPath;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () => showExportDialog(
                  ctx,
                  characterName: 'Alice',
                  messages: messages,
                  shareFile: (path, name) async {
                    sharedPath = path;
                    await gate.future;
                  },
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我确认这份内容可以离开手机'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '分享'));
    await tester.pump();
    await _pumpUntil(tester, () => sharedPath != null, reason: '等待分享回调进入在途状态');
    expect(sharedPath, isNotNull);
    expect(find.text('导出聊天'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('导出聊天'), findsOneWidget);

    gate.complete();
    await _pumpUntil(
      tester,
      () => find.text('导出聊天').evaluate().isEmpty,
      reason: '等待分享完成后关闭弹窗',
    );
    expect(find.text('导出聊天'), findsNothing);
    expect(find.textContaining('已交给系统分享'), findsOneWidget);
  });

  testWidgets('弹窗打开后快照确认内容，外部列表追加不会混入最终导出', (tester) async {
    final liveMessages = <ChatMessage>[messages.first];
    String? sharedPath;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () => showExportDialog(
                  ctx,
                  characterName: 'Alice',
                  messages: liveMessages,
                  shareFile: (path, name) async {
                    sharedPath = path;
                  },
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    final countFinder = find.textContaining('共 1 楼 ·');
    expect(countFinder, findsOneWidget);
    final originalCount = tester.widget<Text>(countFinder).data;

    liveMessages.add(
      const ChatMessage(
        index: 1,
        name: 'Bob',
        isUser: true,
        sendDate: '2025-12-24 12:01:00',
        mes: '弹窗打开后才到达的内容',
        swipeId: 0,
      ),
    );
    // 勾选确认会重建弹窗并读取内容；此时仍须保持打开时的快照。
    await tester.tap(find.text('我确认这份内容可以离开手机'));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(countFinder).data, originalCount);

    await tester.tap(find.widgetWithText(FilledButton, '分享'));
    await tester.pump();
    await _pumpUntil(tester, () => sharedPath != null, reason: '等待快照分享写出完成');
    expect(sharedPath, isNotNull);
    final exported = File(sharedPath!).readAsStringSync();
    expect(exported, contains('你好'));
    expect(exported, isNot(contains('弹窗打开后才到达的内容')));
  });

  testWidgets('关闭时间戳后分享 JSON 不含时间字段且文件名无时间', (tester) async {
    String? sharedPath;
    String? sharedName;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () => showExportDialog(
                  ctx,
                  characterName: 'Alice',
                  messages: messages,
                  shareFile: (p, n) async {
                    sharedPath = p;
                    sharedName = n;
                  },
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('JSON'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('包含时间戳'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我确认这份内容可以离开手机'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '分享'));
    await tester.pump();
    await _pumpUntil(
      tester,
      () => sharedPath != null,
      reason: '等待关闭时间戳后的分享写出完成',
    );
    expect(sharedPath, isNotNull);
    expect(sharedName, 'st-go-Alice.json');
    expect(sharedPath!.endsWith('/st-go-Alice.json'), isTrue);
    final exported = File(sharedPath!).readAsStringSync();
    expect(exported, isNot(contains('exported_at')));
    expect(exported, isNot(contains('send_date')));
    expect(exported, isNot(contains('2025-12-24')));
    expect(exported, isNot(contains('2025-12-25')));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('导出聊天'), findsNothing);
  });

  testWidgets('关闭时间戳后导出到文件的 JSON 无时间字段且文件名无时间', (tester) async {
    final expected = File('${tmp.path}/exports/st-go-Alice.json');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () => showExportDialog(
                  ctx,
                  characterName: 'Alice',
                  messages: messages,
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('JSON'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('包含时间戳'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我确认这份内容可以离开手机'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出到文件'));
    await tester.pump();
    await _pumpUntil(
      tester,
      () => find.text('导出聊天').evaluate().isEmpty,
      reason: '等待导出到文件完成并关闭弹窗',
    );
    expect(find.text('导出聊天'), findsNothing);
    await tester.pump(const Duration(milliseconds: 500));
    expect(expected.existsSync(), isTrue);
    final exported = expected.readAsStringSync();
    expect(exported, isNot(contains('exported_at')));
    expect(exported, isNot(contains('send_date')));
    expect(exported, isNot(contains('2025-12-24')));
    expect(exported, isNot(contains('2025-12-25')));
    final names = Directory('${tmp.path}/exports')
        .listSync()
        .whereType<File>()
        .map((f) => f.uri.pathSegments.last)
        .toList();
    expect(names, ['st-go-Alice.json']);
    expect(exported, isNot(contains('2026')));
  });

  test('exportMimeType 三格式', () {
    expect(exportMimeType(ChatExportFormat.txt), 'text/plain');
    expect(exportMimeType(ChatExportFormat.md), 'text/markdown');
    expect(exportMimeType(ChatExportFormat.json), 'application/json');
  });
}
