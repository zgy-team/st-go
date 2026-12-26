import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/features/settings/settings_page.dart';
import 'package:st_go/state/providers.dart';

class _SwitchSession extends SessionNotifier {
  _SwitchSession(this._initial);

  final SessionState _initial;
  int logoutCalls = 0;

  @override
  SessionState build() => _initial;

  void switchTo(SessionState next) => state = next;

  @override
  Future<void> logout() async {
    logoutCalls++;
    state = const SessionState();
  }
}

class _GatedDb implements AppDb {
  _GatedDb(this._inner, this._gate);

  final AppDb _inner;
  final Future<void> _gate;

  @override
  Future<AppDbStats> stats() async {
    await _gate;
    return _inner.stats();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pumpSettings(
  WidgetTester tester,
  _SwitchSession session, {
  AppDb Function(AppDb realDb)? wrapDb,
}) async {
  databaseFactory = databaseFactoryFfiNoIsolate;
  late AppDb db;
  await tester.runAsync(() async {
    db = await AppDb.open(path: inMemoryDatabasePath);
  });
  addTearDown(() async {
    await tester.runAsync(db.close);
  });
  final providedDb = wrapDb?.call(db) ?? db;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDbProvider.overrideWithValue(providedDb),
        sessionProvider.overrideWith(() => session),
      ],
      child: const MaterialApp(home: SettingsPage()),
    ),
  );
  await tester.pump();
}

Future<void> _openFromSettings(WidgetTester tester, String label) async {
  await tester.scrollUntilVisible(
    find.text(label),
    400,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
  expect(find.byType(AlertDialog), findsOneWidget);
}

List<String> _mockClipboard({Future<void>? hold}) {
  final copied = <String>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          final args = (call.arguments as Map).cast<String, dynamic>();
          final text = args['text'];
          if (text is String) copied.add(text);
          if (hold != null) await hold;
        }
        return null;
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return copied;
}

void main() {
  setUpAll(sqfliteFfiInit);

  const alice = SessionState(
    baseUrl: 'https://alice.example:8443',
    handle: 'alice',
  );
  const bob = SessionState(baseUrl: 'https://bob.example', handle: 'bob');

  testWidgets('退出确认框打开后切换账号，不能注销新账号', (tester) async {
    final session = _SwitchSession(alice);
    await _pumpSettings(tester, session);
    await tester.scrollUntilVisible(
      find.text('退出登录'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, '退出登录'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);

    session.switchTo(bob);
    await tester.pumpAndSettle();
    if (find.byType(AlertDialog).evaluate().isNotEmpty) {
      await tester.tap(find.widgetWithText(FilledButton, '退出'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(session.logoutCalls, 0, reason: '旧账号的确认框不能注销已经切换后的会话');
    expect(identical(session.state, bob), isTrue);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('诊断弹窗打开后切换账号，自动关闭且不能复制旧主机诊断', (tester) async {
    final copied = _mockClipboard();
    final session = _SwitchSession(alice);
    await _pumpSettings(tester, session);
    await _openFromSettings(tester, '诊断信息');
    expect(
      find.textContaining('服务器: alice.example:8443', findRichText: true),
      findsOneWidget,
    );

    session.switchTo(bob);
    await tester.pumpAndSettle();
    if (find.byType(AlertDialog).evaluate().isNotEmpty) {
      await tester.tap(find.widgetWithText(TextButton, '复制'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    expect(copied, isEmpty, reason: '账号切换后不能复制上一会话的主机与计数诊断');
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('诊断信息已复制，可直接贴给开发者'), findsNothing);
  });

  testWidgets('统计读取在途时切换账号，不打开旧请求的诊断弹窗', (tester) async {
    final gate = Completer<void>();
    final session = _SwitchSession(alice);
    await _pumpSettings(
      tester,
      session,
      wrapDb: (realDb) => _GatedDb(realDb, gate.future),
    );
    await tester.scrollUntilVisible(
      find.text('诊断信息'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('诊断信息'));
    await tester.pump();

    session.switchTo(bob);
    await tester.pump();
    gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('同一会话内诊断复制仍正常工作', (tester) async {
    final copied = _mockClipboard();
    final session = _SwitchSession(alice);
    await _pumpSettings(tester, session);
    await _openFromSettings(tester, '诊断信息');

    await tester.tap(find.widgetWithText(TextButton, '复制'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(copied, hasLength(1));
    expect(copied.single, contains('服务器: alice.example:8443'));
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('诊断信息已复制，可直接贴给开发者'), findsOneWidget);
  });

  testWidgets('诊断复制在途时切换账号，立即关闭且不提示成功', (tester) async {
    final hold = Completer<void>();
    addTearDown(() {
      if (!hold.isCompleted) hold.complete();
    });
    _mockClipboard(hold: hold.future);
    final session = _SwitchSession(alice);
    await _pumpSettings(tester, session);
    await _openFromSettings(tester, '诊断信息');
    await tester.tap(find.widgetWithText(TextButton, '复制'));
    await tester.pump();
    expect(
      find.textContaining('服务器: alice.example:8443', findRichText: true),
      findsOneWidget,
    );

    session.switchTo(bob);
    await tester.pumpAndSettle();

    expect(
      find.byType(AlertDialog),
      findsNothing,
      reason: '剪贴板写入尚未返回时也必须先关掉旧会话的诊断弹窗',
    );
    expect(
      find.textContaining('服务器: alice.example:8443', findRichText: true),
      findsNothing,
    );

    hold.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('诊断信息已复制，可直接贴给开发者'), findsNothing);
  });
}
