import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:st_go/features/reader/export.dart';
import 'package:st_go/features/reader/export_sheet.dart';
import 'package:st_protocol/st_protocol.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.root);
  final String root;

  @override
  Future<String?> getTemporaryPath() async => root;

  @override
  Future<String?> getApplicationDocumentsPath() async => root;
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
    for (var i = 0; i < 20 && sharedPath == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    expect(sharedPath, isNotNull);
    expect(sharedName, endsWith('.md'));
    expect(File(sharedPath!).readAsStringSync(), contains('你好'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('导出聊天'), findsNothing);
  });

  test('exportMimeType 三格式', () {
    expect(exportMimeType(ChatExportFormat.txt), 'text/plain');
    expect(exportMimeType(ChatExportFormat.md), 'text/markdown');
    expect(exportMimeType(ChatExportFormat.json), 'application/json');
  });
}
