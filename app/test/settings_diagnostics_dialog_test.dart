import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/features/settings/settings_page.dart';
import 'package:st_go/state/providers.dart';

Future<AppDb> _pumpSettings(WidgetTester tester) async {
  databaseFactory = databaseFactoryFfiNoIsolate;
  late AppDb db;
  await tester.runAsync(() async {
    db = await AppDb.open(path: inMemoryDatabasePath);
  });
  addTearDown(() async {
    await tester.runAsync(db.close);
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appDbProvider.overrideWithValue(db)],
      child: const MaterialApp(home: SettingsPage()),
    ),
  );
  await tester.pump();
  await tester.scrollUntilVisible(
    find.text('诊断信息'),
    400,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('诊断信息'));
  await tester.pumpAndSettle();
  expect(find.byType(AlertDialog), findsOneWidget);
  return db;
}

void main() {
  setUpAll(sqfliteFfiInit);

  testWidgets('诊断复制失败时留在弹窗显示错误，重试成功后关闭并提示', (tester) async {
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

    await _pumpSettings(tester);
    await tester.tap(find.widgetWithText(TextButton, '复制'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(calls, 1);
    expect(tester.takeException(), isNull);
    expect(find.textContaining('复制失败：'), findsOneWidget);
    expect(find.text('诊断信息'), findsWidgets);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '复制'))
          .onPressed,
      isNotNull,
    );

    shouldFail = false;
    await tester.tap(find.widgetWithText(TextButton, '复制'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, 2);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('诊断信息已复制，可直接贴给开发者'), findsOneWidget);
  });

  testWidgets('诊断复制在途时禁用重复提交并阻止遮罩关闭，完成后提示', (tester) async {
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

    await _pumpSettings(tester);
    await tester.tap(find.widgetWithText(TextButton, '复制'));
    await tester.pump();
    expect(calls, 1);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '复制'))
          .onPressed,
      isNull,
    );
    await tester.tap(
      find.widgetWithText(TextButton, '复制'),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(calls, 1);
    // 复制在途时点遮罩不能关闭弹窗，避免丢失成功或失败反馈。
    await tester.tapAt(const Offset(5, 5));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AlertDialog), findsOneWidget);

    gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('诊断信息已复制，可直接贴给开发者'), findsOneWidget);
  });

  testWidgets('统计读取未完成时连续点击诊断只打开一个弹窗', (tester) async {
    databaseFactory = databaseFactoryFfiNoIsolate;
    late AppDb db;
    await tester.runAsync(() async {
      db = await AppDb.open(path: inMemoryDatabasePath);
    });
    addTearDown(() async {
      await tester.runAsync(db.close);
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDbProvider.overrideWithValue(db)],
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('诊断信息'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final tile = find.text('诊断信息');
    await tester.tap(tile);
    // 不等统计查询返回就再次点击，模拟手抖/连点。
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
  });
}
