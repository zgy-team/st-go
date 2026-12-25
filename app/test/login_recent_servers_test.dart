import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_go/core/session_store.dart';
import 'package:st_go/features/auth/login_page.dart';
import 'package:st_go/state/providers.dart';

class _FakeSecure implements SecureKeyValueStore {
  final Map<String, String> values = {};
  bool failRead = false;

  @override
  Future<String?> read(String key) async {
    if (failRead) throw StateError('keyring locked');
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

Future<void> _pumpLogin(WidgetTester tester, SessionStore store) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [sessionStoreProvider.overrideWithValue(store)],
      child: const MaterialApp(home: LoginPage()),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  late Directory dir;
  late _FakeSecure secure;
  late SessionStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('stgo_login_');
    secure = _FakeSecure();
    store = SessionStore(secure: secure, supportDirectory: () async => dir);
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  testWidgets('登录页展示最近服务器并预填最近一条，点击旧条目回填地址', (tester) async {
    await store.rememberServer('https://old.example:8443');
    await store.rememberServer('https://new.example');
    await _pumpLogin(tester, store);

    expect(find.text('最近使用'), findsOneWidget);
    final field = tester.widget<TextFormField>(
      find.byKey(const ValueKey('login-server')),
    );
    expect(field.controller!.text, 'https://new.example');

    await tester.tap(
      find.byKey(const ValueKey('recent-server-https://old.example:8443')),
    );
    await tester.pump();
    expect(field.controller!.text, 'https://old.example:8443');
    expect(
      find.byKey(const ValueKey('recent-server-https://new.example')),
      findsOneWidget,
    );
  });

  testWidgets('没有最近服务器时不显示区块，服务器地址输入框为空', (tester) async {
    await _pumpLogin(tester, store);
    expect(find.text('最近使用'), findsNothing);
    final field = tester.widget<TextFormField>(
      find.byKey(const ValueKey('login-server')),
    );
    expect(field.controller!.text, isEmpty);
  });

  testWidgets('安全存储读取失败时隐藏最近服务器且登录页不抛异常', (tester) async {
    await store.rememberServer('https://hidden.example');
    secure.failRead = true;
    await _pumpLogin(tester, store);
    expect(find.text('最近使用'), findsNothing);
    expect(tester.takeException(), isNull);
    final field = tester.widget<TextFormField>(
      find.byKey(const ValueKey('login-server')),
    );
    expect(field.controller!.text, isEmpty);
  });

  testWidgets('320dp 宽 + 200% 字体下最近服务器长地址不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await store.rememberServer(
      'https://very-long-recent-server-host.example.com:8443/path',
    );
    await _pumpLogin(tester, store);
    expect(find.text('最近使用'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
