import 'dart:convert';
import 'dart:io';

import 'package:st_client/st_client.dart';
import 'package:st_protocol/st_protocol.dart';
import 'package:test/test.dart';

/// 模拟 home-auth（Caddy forward_auth）在 ST 前面：没有 home_sso
/// cookie 时 /csrf-token 会 302 到 /__auth/login。
void main() {
  late HttpServer server;
  late String baseUrl;
  var requireTotp = false;
  var loggedInAtGateway = false;
  String? gatewayRedirectLocation;

  Future<void> respondJson(
    HttpResponse res,
    Object? body, {
    int status = 200,
    List<String> setCookie = const [],
  }) async {
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    if (setCookie.isNotEmpty) res.headers.set('set-cookie', setCookie);
    res.write(jsonEncode(body));
    await res.close();
  }

  void redirect(HttpResponse res, String location, {String? cookie}) {
    res.statusCode = 302;
    res.headers.set('location', location);
    if (cookie != null) res.headers.set('set-cookie', cookie);
    res.close();
  }

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://127.0.0.1:${server.port}';
    server.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      final path = req.uri.path;
      final cookie = req.headers.value('cookie') ?? '';
      final hasSso = cookie.contains('home_sso=ok');

      if (req.method == 'GET' && path == '/csrf-token') {
        if (!hasSso) {
          redirect(req.response, '/__auth/login?rd=%2Fcsrf-token');
          return;
        }
        await respondJson(req.response, {'token': 'tok-1'});
        return;
      }
      if (req.method == 'POST' && path == '/__auth/login') {
        final form = Uri.splitQueryString(body);
        if (form['user'] == 'u' && form['pass'] == 'p') {
          if (requireTotp) {
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.html;
            req.response.write(
              '<form method="post" action="/__auth/login/2fa">'
              '<input type="hidden" name="pending" value="pend-1">'
              '<input id="c" name="code"></form>',
            );
            await req.response.close();
            return;
          }
          if (gatewayRedirectLocation != null) {
            redirect(req.response, gatewayRedirectLocation!);
            return;
          }
          loggedInAtGateway = true;
          redirect(
            req.response,
            '/',
            cookie: 'home_sso=ok; Path=/; Max-Age=3600; HttpOnly; Secure; SameSite=Lax',
          );
          return;
        }
        req.response.statusCode = 401;
        req.response.write('bad');
        await req.response.close();
        return;
      }
      if (req.method == 'POST' && path == '/__auth/login/2fa') {
        final form = Uri.splitQueryString(body);
        if (form['pending'] == 'pend-1' && form['code'] == '123456') {
          redirect(req.response, '/', cookie: 'home_sso=ok; Path=/; HttpOnly');
          return;
        }
        req.response.statusCode = 401;
        req.response.write('bad code');
        await req.response.close();
        return;
      }
      if (req.method == 'POST' && path == '/api/users/login') {
        if (!hasSso) {
          redirect(req.response, '/__auth/login');
          return;
        }
        final data = jsonDecode(body) as Map;
        if (data['handle'] == 'u' && data['password'] == 'p') {
          await respondJson(
            req.response,
            {'handle': 'u'},
            setCookie: ['session=s1; Path=/; HttpOnly'],
          );
          return;
        }
        await respondJson(req.response, {'error': true}, status: 403);
        return;
      }
      await respondJson(req.response, {'error': true}, status: 404);
    });
  });

  tearDownAll(() async {
    await server.close(force: true);
  });

  setUp(() {
    requireTotp = false;
    loggedInAtGateway = false;
    gatewayRedirectLocation = null;
  });

  test('没有站点 cookie 时报 GATEWAY_REQUIRED，站点登录后 ST 登录成功', () async {
    final client = SillyTavernClient(baseUrl: baseUrl);
    try {
      await client.login(handle: 'u', password: 'p');
      fail('should throw');
    } on StException catch (e) {
      expect(e.code, 'GATEWAY_REQUIRED');
      expect(e.userMessage, contains('站点'));
    }

    try {
      await client.gatewayLogin(user: 'u', password: 'wrong');
      fail('should throw');
    } on StException catch (e) {
      expect(e.code, 'GATEWAY_INVALID_CREDENTIALS');
    }

    await client.gatewayLogin(user: 'u', password: 'p');
    expect(loggedInAtGateway, isTrue);
    await client.login(handle: 'u', password: 'p');
    expect(client.exportSession()['csrf'], 'tok-1');
    client.close();
  });

  test('站点开了两步验证：先报 pending，再带验证码过', () async {
    requireTotp = true;
    final client = SillyTavernClient(baseUrl: baseUrl);
    try {
      await client.login(handle: 'u', password: 'p');
      fail('should throw');
    } on StException catch (e) {
      expect(e.code, 'GATEWAY_REQUIRED');
    }

    String? pending;
    try {
      await client.gatewayLogin(user: 'u', password: 'p');
      fail('should throw');
    } on StException catch (e) {
      expect(e.code, 'GATEWAY_TOTP_REQUIRED');
      pending = e.detail;
      expect(pending, 'pend-1');
    }

    try {
      await client.gatewayLogin(
        user: 'u',
        password: 'p',
        code: '000000',
        pending: pending,
      );
      fail('should throw');
    } on StException catch (e) {
      expect(e.code, 'GATEWAY_INVALID_CREDENTIALS');
    }

    await client.gatewayLogin(
      user: 'u',
      password: 'p',
      code: '123456',
      pending: pending,
    );
    await client.login(handle: 'u', password: 'p');
    client.close();
  });

  test('站点登录被重定向回认证页时不能把 3xx 当作成功', () async {
    gatewayRedirectLocation = '/__auth/login?error=1';
    final client = SillyTavernClient(baseUrl: baseUrl);
    try {
      await client.gatewayLogin(user: 'u', password: 'p');
      fail('should throw');
    } on StException catch (e) {
      expect(e.code, 'GATEWAY_BAD_RESPONSE');
    }
    // 失败的 3xx 不能伪报站点已登录。
    expect(client.exportSession()['handle'], isNull);
    expect(client.exportSession()['csrf'], isNull);
    client.close();
  });

  test('站点登录重定向到其他来源时拒绝且不当作成功', () async {
    gatewayRedirectLocation = 'https://evil.example/after-login';
    final client = SillyTavernClient(baseUrl: baseUrl);
    try {
      await client.gatewayLogin(user: 'u', password: 'p');
      fail('should throw');
    } on StException catch (e) {
      expect(e.code, 'REDIRECT_BLOCKED');
    }
    expect(client.exportSession()['handle'], isNull);
    client.close();
  });

  test('站点登录 3xx 缺少 Location 时按异常响应处理', () async {
    gatewayRedirectLocation = '';
    final client = SillyTavernClient(baseUrl: baseUrl);
    try {
      await client.gatewayLogin(user: 'u', password: 'p');
      fail('should throw');
    } on StException catch (e) {
      expect(e.code, 'GATEWAY_BAD_RESPONSE');
    }
    expect(client.exportSession()['handle'], isNull);
    client.close();
  });
}
