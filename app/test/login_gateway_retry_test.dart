import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_go/features/auth/login_page.dart';
import 'package:st_go/state/providers.dart';
import 'package:st_protocol/st_protocol.dart';

/// 记录登录页发给会话层的调用；用可编排错误模拟 home-auth / ST 的两段登录。
class _LoginFlowSession extends SessionNotifier {
  final List<String?> gatewayErrors = [];
  final List<String?> loginErrors = [];
  final List<String> gatewayUrls = [];
  final List<String> gatewayUsers = [];
  final List<String> gatewayPasswords = [];
  final List<String?> gatewayCodes = [];
  final List<String?> gatewayPendings = [];
  final List<String> loginUrls = [];
  final List<String> loginPasswords = [];
  Completer<void>? loginGate;
  int gatewayCalls = 0;
  int loginCalls = 0;

  @override
  SessionState build() => const SessionState();

  StException _error(String code) => StException(
    StChannel.protocol,
    code,
    detail: code == 'GATEWAY_TOTP_REQUIRED' ? 'pend-1' : null,
  );

  @override
  Future<void> loginGateway({
    required String baseUrl,
    required String user,
    required String password,
    String? code,
    String? pending,
  }) async {
    final index = gatewayCalls++;
    gatewayUrls.add(baseUrl);
    gatewayUsers.add(user);
    gatewayPasswords.add(password);
    gatewayCodes.add(code);
    gatewayPendings.add(pending);
    if (index >= gatewayErrors.length) return;
    final error = gatewayErrors[index];
    if (error != null) throw _error(error);
  }

  @override
  Future<void> login({
    required String baseUrl,
    required String handle,
    required String password,
  }) async {
    final index = loginCalls++;
    loginUrls.add(baseUrl);
    loginPasswords.add(password);
    final gate = loginGate;
    if (gate != null) await gate.future;
    if (index >= loginErrors.length) return;
    final error = loginErrors[index];
    if (error != null) throw _error(error);
  }
}

Future<void> _pumpLogin(WidgetTester tester, _LoginFlowSession session) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [sessionProvider.overrideWith(() => session)],
      child: const MaterialApp(home: LoginPage()),
    ),
  );
  await tester.pump();
}

Future<void> _enter(WidgetTester tester, int fieldIndex, String value) async {
  await tester.enterText(find.byType(TextFormField).at(fieldIndex), value);
  await tester.pump();
}

Future<void> _submit(WidgetTester tester) async {
  await tester.ensureVisible(find.byType(FilledButton));
  await tester.pump();
  await tester.tap(find.byType(FilledButton));
  await tester.pump();
  await tester.pumpAndSettle();
}

Future<void> _startWithGatewayRequired(
  WidgetTester tester,
  _LoginFlowSession session,
  String baseUrl,
) async {
  await _pumpLogin(tester, session);
  await _enter(tester, 0, baseUrl);
  await _enter(tester, 1, 'u');
  await _enter(tester, 2, 'wrong');
  await _submit(tester);
  expect(session.loginCalls, 1);
  expect(find.text('站点统一登录（home-auth）'), findsOneWidget);
}

void main() {
  testWidgets('站点登录成功后 ST 密码错误，修正重试不重复提交站点认证', (tester) async {
    final session = _LoginFlowSession()
      ..loginErrors.addAll(['GATEWAY_REQUIRED', 'INVALID_CREDENTIALS', null])
      // 旧实现重试时会再 POST 一次站点登录；开两步验证的站点会重新要求验证码。
      ..gatewayErrors.addAll([null, 'GATEWAY_TOTP_REQUIRED']);
    await _startWithGatewayRequired(tester, session, 'https://st.test');

    await _enter(tester, 4, 'gw');
    await _submit(tester);
    expect(session.gatewayCalls, 1);
    expect(session.loginCalls, 2);
    expect(find.text('两步验证码（6 位）'), findsNothing);

    await _enter(tester, 2, 'correct');
    await _submit(tester);

    expect(find.text('两步验证码（6 位）'), findsNothing);
    expect(session.gatewayCalls, 1, reason: '站点认证已通过，不应再次提交站点凭据');
    expect(session.loginCalls, 3);
    expect(session.loginPasswords, ['wrong', 'wrong', 'correct']);
  });

  testWidgets('两步验证通过后 ST 登录失败，重试直接走 ST 登录并保留站点账号', (tester) async {
    final session = _LoginFlowSession()
      ..loginErrors.addAll(['GATEWAY_REQUIRED', 'INVALID_CREDENTIALS', null])
      ..gatewayErrors.addAll([
        'GATEWAY_TOTP_REQUIRED',
        null,
        'GATEWAY_TOTP_REQUIRED',
      ]);
    await _startWithGatewayRequired(tester, session, 'https://st.test');

    await _enter(tester, 4, 'gw');
    await _submit(tester);
    expect(session.gatewayCalls, 1);
    expect(session.loginCalls, 1);
    expect(find.text('两步验证码（6 位）'), findsOneWidget);

    await _enter(tester, 5, '123456');
    await _submit(tester);
    expect(session.gatewayCalls, 2);
    expect(session.gatewayCodes, [null, '123456']);
    expect(session.gatewayPendings, [null, 'pend-1']);
    expect(session.loginCalls, 2);
    expect(find.text('两步验证码（6 位）'), findsNothing);

    await _enter(tester, 2, 'correct');
    await _submit(tester);

    expect(find.text('两步验证码（6 位）'), findsNothing);
    expect(session.gatewayCalls, 2, reason: '修正 ST 密码不应重新触发站点两步验证');
    expect(session.loginCalls, 3);
    expect(session.loginPasswords, ['wrong', 'wrong', 'correct']);
  });

  testWidgets('站点登录通过后修改服务器地址，必须为新服务器重新过站点登录', (tester) async {
    final session = _LoginFlowSession()
      ..loginErrors.addAll(['GATEWAY_REQUIRED', 'INVALID_CREDENTIALS', null])
      ..gatewayErrors.addAll([null, null]);
    await _startWithGatewayRequired(tester, session, 'https://a.test');

    await _enter(tester, 4, 'gw');
    await _submit(tester);
    expect(session.gatewayCalls, 1);
    expect(session.loginCalls, 2);

    await _enter(tester, 0, 'https://b.test');
    await _submit(tester);

    expect(session.gatewayCalls, 2);
    expect(session.gatewayUrls, ['https://a.test', 'https://b.test']);
    expect(session.loginCalls, 3);
    expect(session.loginUrls, [
      'https://a.test',
      'https://a.test',
      'https://b.test',
    ]);
  });

  testWidgets('登录进行中再次点击不会发起第二条登录请求', (tester) async {
    final session = _LoginFlowSession()
      ..loginErrors.addAll([null])
      ..loginGate = Completer<void>();
    await _pumpLogin(tester, session);
    await _enter(tester, 0, 'https://st.test');
    await _enter(tester, 1, 'u');
    await _enter(tester, 2, 'pw');

    await tester.tap(find.byType(FilledButton));
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    expect(session.loginCalls, 1);

    session.loginGate!.complete();
    await tester.pumpAndSettle();
    expect(session.loginCalls, 1);
  });

  testWidgets('站点两步验证待定时修改服务器地址，不沿用旧服务器的挑战', (tester) async {
    final session = _LoginFlowSession()
      ..loginErrors.addAll(['GATEWAY_REQUIRED', null])
      ..gatewayErrors.addAll(['GATEWAY_TOTP_REQUIRED', null]);
    await _startWithGatewayRequired(tester, session, 'https://a.test');

    await _enter(tester, 4, 'gw');
    await _submit(tester);
    expect(session.gatewayCalls, 1);
    expect(find.text('两步验证码（6 位）'), findsOneWidget);

    // 旧实现只在已通过站点认证时重置；两步验证待定期间换服务器，
    // 仍要求输入旧服务器的验证码，并把旧 pending 提交给新服务器。
    await _enter(tester, 0, 'https://b.test');
    expect(find.text('两步验证码（6 位）'), findsNothing);
    await _submit(tester);

    expect(session.gatewayCalls, 2);
    expect(session.gatewayUrls, ['https://a.test', 'https://b.test']);
    expect(session.gatewayCodes, [null, null]);
    expect(session.gatewayPendings, [null, null]);
    expect(find.text('两步验证码（6 位）'), findsNothing);
  });

  testWidgets('站点两步验证待定时修改站点账号，放弃旧账号挑战', (tester) async {
    final session = _LoginFlowSession()
      ..loginErrors.addAll(['GATEWAY_REQUIRED', null])
      ..gatewayErrors.addAll(['GATEWAY_TOTP_REQUIRED', null]);
    await _startWithGatewayRequired(tester, session, 'https://a.test');

    await _enter(tester, 4, 'gw');
    await _submit(tester);
    expect(session.gatewayCalls, 1);
    expect(session.gatewayUsers, ['u']);
    expect(session.gatewayPendings, [null]);
    expect(find.text('两步验证码（6 位）'), findsOneWidget);

    // 旧实现只在站点认证已通过时重置；待验证码期间改站点账号，
    // 仍保留旧 pending 并把新账号凭据配上旧挑战提交。
    await _enter(tester, 3, 'other');
    expect(find.text('两步验证码（6 位）'), findsNothing);
    await _submit(tester);

    expect(session.gatewayCalls, 2);
    expect(session.gatewayUsers, ['u', 'other']);
    expect(session.gatewayPasswords, ['gw', 'gw']);
    expect(session.gatewayCodes, [null, null]);
    expect(session.gatewayPendings, [null, null]);
    expect(find.text('两步验证码（6 位）'), findsNothing);
    expect(session.loginCalls, 2);
  });

  testWidgets('站点两步验证待定时修改站点密码，不沿用旧验证码', (tester) async {
    final session = _LoginFlowSession()
      ..loginErrors.addAll(['GATEWAY_REQUIRED', null])
      ..gatewayErrors.addAll(['GATEWAY_TOTP_REQUIRED', null]);
    await _startWithGatewayRequired(tester, session, 'https://a.test');

    await _enter(tester, 4, 'gw');
    await _submit(tester);
    expect(find.text('两步验证码（6 位）'), findsOneWidget);

    await _enter(tester, 5, '123456');
    await _enter(tester, 4, 'newpw');
    expect(find.text('两步验证码（6 位）'), findsNothing);
    await _submit(tester);

    expect(session.gatewayCalls, 2);
    expect(session.gatewayUsers, ['u', 'u']);
    expect(session.gatewayPasswords, ['gw', 'newpw']);
    expect(session.gatewayCodes, [null, null]);
    expect(session.gatewayPendings, [null, null]);
    expect(find.text('两步验证码（6 位）'), findsNothing);
    expect(session.loginCalls, 2);
  });
}
