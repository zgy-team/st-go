import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:st_protocol/st_protocol.dart';

import 'cookie_store.dart';

/// 一张配图请求的取消句柄：滚动离屏且无其他可见引用时取消在途下载。
class ChatImageRequest {
  final CancelToken _token = CancelToken();
  final Completer<void> _cancelled = Completer<void>();

  bool get isCancelled => _token.isCancelled;

  /// 取消发生后完成（重复取消返回同一个 Future）。
  Future<void> get whenCancelled => _cancelled.future;

  void cancel() {
    if (_token.isCancelled) return;
    _token.cancel('chat image request cancelled');
    if (!_cancelled.isCompleted) _cancelled.complete();
  }
}

/// SillyTavern 1.19.0 REST 客户端（M1 只用核心接口）。
///
/// - GET `/csrf-token` 拿 token，之后所有 POST 带 `x-csrf-token`；
/// - 自管 cookie，[exportSession] / [restoreSession] 供加密存储持久化；
/// - 所有失败统一抛 [StException]。
class SillyTavernClient {
  SillyTavernClient({required String baseUrl, Dio? dio})
    : baseUrl = normalizeBaseUrl(baseUrl),
      _dio = dio ?? Dio() {
    _validateBaseUrl(this.baseUrl);
    _dio.options = _dio.options.copyWith(
      baseUrl: this.baseUrl,
      validateStatus: (_) => true,
      // 凭据只发给用户配置的同源服务器；跨源重定向一律不跟随。
      followRedirects: false,
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 60),
      sendTimeout: const Duration(seconds: 20),
      responseType: ResponseType.plain,
      headers: {..._dio.options.headers, 'Accept': 'application/json'},
    );
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (_isSameOrigin(options.uri)) {
            final cookie = cookies.header;
            if (cookie != null) options.headers['Cookie'] = cookie;
            final csrf = _csrf;
            if (csrf != null && options.method.toUpperCase() == 'POST') {
              options.headers['x-csrf-token'] = csrf;
            }
          }
          handler.next(options);
        },
        onResponse: (response, handler) {
          _absorb(response);
          handler.next(response);
        },
        onError: (error, handler) {
          final response = error.response;
          if (response != null) _absorb(response);
          handler.next(error);
        },
      ),
    );
  }

  final String baseUrl;
  final Dio _dio;
  final CookieStore cookies = CookieStore();
  String? _csrf;
  String? _handle;

  static bool _isLoopbackHost(String host) {
    final h = host.toLowerCase();
    if (h == 'localhost' || h == '::1') return true;
    final parts = h.split('.');
    return parts.length == 4 &&
        parts[0] == '127' &&
        parts.skip(1).every((p) {
          final n = int.tryParse(p);
          return n != null && n >= 0 && n <= 255;
        });
  }

  static void _validateBaseUrl(String normalized) {
    final uri = Uri.tryParse(normalized);
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        (uri.scheme != 'https' &&
            !(uri.scheme == 'http' && _isLoopbackHost(uri.host)))) {
      throw const StException(StChannel.network, 'INSECURE_HTTP');
    }
  }

  bool _isSameOrigin(Uri uri) {
    final base = Uri.parse(baseUrl);
    return uri.scheme == base.scheme &&
        uri.host.toLowerCase() == base.host.toLowerCase() &&
        uri.port == base.port;
  }

  static String normalizeBaseUrl(String raw) {
    var v = raw.trim();
    if (v.isEmpty) return '';
    if (!v.startsWith('http://') && !v.startsWith('https://')) {
      v = 'https://$v';
    }
    while (v.endsWith('/')) {
      v = v.substring(0, v.length - 1);
    }
    return v;
  }

  void _absorb(Response<dynamic> response) {
    if (!_isSameOrigin(response.requestOptions.uri)) return;
    final map = response.headers.map['set-cookie'];
    if (map != null && map.isNotEmpty) cookies.absorb(map);
  }

  /// 持久化会话 {baseUrl, cookies, csrf}（调 [CookieStore.toJson]）。
  Map<String, Object?> exportSession() => {
    'baseUrl': baseUrl,
    'cookies': cookies.toJson(),
    'csrf': _csrf,
    if (_handle != null) 'handle': _handle,
  };

  /// 还原本地保存的会话；cookie 值原样恢复（过期时间保留）。
  /// 保存的 baseUrl 与当前客户端不同源时拒绝恢复，避免把 A 站凭据发给 B 站。
  void restoreSession(Map<String, Object?> session) {
    final saved = session['baseUrl'];
    if (saved is! String || normalizeBaseUrl(saved) != baseUrl) return;
    final c = session['cookies'];
    if (c is Map) {
      final headers = <String>[];
      for (final e in c.entries) {
        final v = e.value;
        if (v is Map) {
          final value = v['v'];
          if (value is! String) continue;
          final exp = v['exp'];
          final expPart = exp is int
              ? '; expires=${HttpDate.format(DateTime.fromMillisecondsSinceEpoch(exp, isUtc: true))}'
              : '';
          headers.add('${e.key}=$value$expPart');
        } else if (v is String) {
          headers.add('${e.key}=$v');
        }
      }
      cookies.absorb(headers);
    }
    final csrf = session['csrf'];
    if (csrf is String && csrf.isNotEmpty) _csrf = csrf;
    final handle = session['handle'];
    _handle = handle is String ? handle : null;
  }

  void clearSession() {
    cookies.clear();
    _csrf = null;
    _handle = null;
  }

  Future<String> _ensureCsrf() async {
    if (_csrf != null && _csrf!.isNotEmpty) return _csrf!;
    final Response<String> response;
    try {
      // 不自动跟随 3xx：被 home-auth（Caddy forward_auth）拦住时是
      // 302 → /__auth/login，要识别出来交给界面做站点登录。
      response = await _dio.get<String>(
        '/csrf-token',
        options: Options(followRedirects: false, validateStatus: (_) => true),
      );
    } on DioException catch (e) {
      throw _mapDio(e);
    }
    final status = response.statusCode ?? 0;
    if (status >= 300 && status < 400) {
      final location = response.headers.value('location') ?? '';
      if (location.contains('/__auth/')) {
        throw StException(
          StChannel.protocol,
          'GATEWAY_REQUIRED',
          statusCode: status,
          detail: _short(location),
        );
      }
      throw StException(
        StChannel.network,
        'HTTP',
        statusCode: status,
        detail: _short(location),
      );
    }
    if (status != 200 && status != 204) {
      throw StException(
        StChannel.network,
        'HTTP',
        statusCode: status,
        detail: _short(response.data),
      );
    }
    final text = response.data ?? '';
    final token = _jsonField(text, 'token');
    if (token is! String || token.isEmpty) {
      throw const StException(
        StChannel.protocol,
        'BAD_RESPONSE',
        detail: 'csrf',
      );
    }
    _csrf = token;
    return token;
  }

  /// home-auth 站点统一登录页（只在 [login] 报 GATEWAY_REQUIRED 后调用）。
  ///
  /// 成功后 `home_sso` cookie 已由拦截器保存；开了两步验证时第一次会抛
  /// `GATEWAY_TOTP_REQUIRED`（detail 里是 pending），再带 [code] 和
  /// [pending] 调一次。
  Future<void> gatewayLogin({
    required String user,
    required String password,
    String? code,
    String? pending,
  }) async {
    final Map<String, String> form;
    final String path;
    if (pending != null && pending.isNotEmpty) {
      path = '/__auth/login/2fa';
      form = {'pending': pending, 'code': (code ?? '').trim(), 'rd': '/'};
    } else {
      path = '/__auth/login';
      form = {'user': user.trim(), 'pass': password, 'rd': '/'};
    }
    final body = form.entries
        .map(
          (e) =>
              '${Uri.encodeQueryComponent(e.key)}='
              '${Uri.encodeQueryComponent(e.value)}',
        )
        .join('&');
    final Response<String> response;
    try {
      response = await _dio.post<String>(
        path,
        data: body,
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          followRedirects: false,
          validateStatus: (_) => true,
        ),
      );
    } on DioException catch (e) {
      throw _mapDio(e);
    }
    final status = response.statusCode ?? 0;
    if (status >= 300 && status < 400) {
      final rawLocation = response.headers.value('location')?.trim();
      final parsed = rawLocation == null || rawLocation.isEmpty
          ? null
          : Uri.tryParse(rawLocation);
      if (parsed == null) {
        throw StException(
          StChannel.protocol,
          'GATEWAY_BAD_RESPONSE',
          statusCode: status,
        );
      }
      // 只有跳回本站非认证页才可能是站点登录成功；被 302 送回
      // /__auth/login（密码错误/会话未建立）或送往其他源都不是成功。
      final target = Uri.parse(baseUrl).resolveUri(parsed).normalizePath();
      if (!_isSameOrigin(target)) {
        throw StException(
          StChannel.network,
          'REDIRECT_BLOCKED',
          statusCode: status,
          detail: _short(rawLocation),
        );
      }
      final path = target.path;
      if (path == '/__auth' || path.startsWith('/__auth/')) {
        throw StException(
          StChannel.protocol,
          'GATEWAY_BAD_RESPONSE',
          statusCode: status,
          detail: _short(rawLocation),
        );
      }
      _csrf = null;
      _handle = user.trim();
      return;
    }
    if (status == 200) {
      final html = response.data ?? '';
      final m =
          RegExp(r'name="pending"\s+value="([^"]+)"').firstMatch(html) ??
          RegExp(r'value="([^"]+)"\s+name="pending"').firstMatch(html);
      if (m != null) {
        throw StException(
          StChannel.protocol,
          'GATEWAY_TOTP_REQUIRED',
          statusCode: status,
          detail: m.group(1),
        );
      }
      throw const StException(StChannel.protocol, 'GATEWAY_BAD_RESPONSE');
    }
    if (status == 401) {
      throw StException(
        StChannel.protocol,
        'GATEWAY_INVALID_CREDENTIALS',
        statusCode: status,
      );
    }
    if (status == 429) {
      throw StException(StChannel.protocol, 'RATE_LIMITED', statusCode: status);
    }
    if (status == 403) {
      throw StException(
        StChannel.protocol,
        'GATEWAY_FORBIDDEN',
        statusCode: status,
      );
    }
    throw StException(
      StChannel.network,
      'HTTP',
      statusCode: status,
      detail: _short(response.data),
    );
  }

  /// 登录；成功后重新取 csrf（SillyTavern 登录会轮换会话 cookie）。
  Future<void> login({required String handle, required String password}) async {
    await _ensureCsrf();
    await _send(
      () => _dio.post<String>(
        '/api/users/login',
        data: {'handle': handle, 'password': password},
        options: Options(contentType: Headers.jsonContentType),
      ),
      login: true,
    );
    _csrf = null;
    await _ensureCsrf();
    _handle = handle;
  }

  Future<void> logout() async {
    await _send(
      () => _dio.post<String>(
        '/api/users/logout',
        data: const <String, Object?>{},
      ),
    );
    clearSession();
  }

  Future<List<CharacterCard>> charactersAll() async {
    final text = await _send(
      () => _dio.post<String>(
        '/api/characters/all',
        data: const <String, Object?>{},
        options: Options(contentType: Headers.jsonContentType),
      ),
    );
    final decoded = _tryDecode(text);
    if (decoded is! List) {
      throw const StException(
        StChannel.protocol,
        'BAD_RESPONSE',
        detail: 'characters',
      );
    }
    return [
      for (final item in decoded)
        if (item is Map) CharacterCard.fromJson(item.cast<String, Object?>()),
    ];
  }

  /// 头像/背景缩略图（GET /thumbnail，同源 baseUrl + 登录 cookie）。
  ///
  /// [file] 只接受不带路径分隔符的纯文件名；找不到（404）或登录被挡（3xx）
  /// 返回 null，界面退回首字占位。网络/超时仍抛 [StException]。
  Future<Uint8List?> thumbnail({
    required String file,
    String type = 'avatar',
  }) async {
    if (type != 'avatar' && type != 'bg' && type != 'persona') return null;
    if (file.isEmpty || file.contains('/') || file.contains('\\')) return null;
    final Response<List<int>> response;
    try {
      response = await _dio.get<List<int>>(
        '/thumbnail',
        queryParameters: {'type': type, 'file': file},
        options: Options(
          responseType: ResponseType.bytes,
          followRedirects: false,
        ),
      );
    } on DioException catch (e) {
      throw _mapDio(e);
    }
    final status = response.statusCode ?? 0;
    final bytes = response.data;
    if (status != 200 || bytes == null || bytes.isEmpty) return null;
    return Uint8List.fromList(bytes);
  }

  /// 单张聊天配图的大小上限（12 MiB）。超限在读取流时即中止，不整张进内存。
  static const int maxChatImageBytes = 12 * 1024 * 1024;

  static const Set<String> _chatImageMimeTypes = {
    'image/png',
    'image/jpeg',
    'image/jpg',
    'image/webp',
    'image/gif',
    'image/avif',
  };

  /// 拉取柏宝绘等插件生成的消息配图（GET 同源受限路径，自动带会话 cookie）。
  ///
  /// - 路径先按 [normalizeChatImagePath] 白名单校验，不合法直接抛
  ///   `IMAGE_PATH_BLOCKED`，不发任何请求；
  /// - `followRedirects:false`：3xx 抛 `REDIRECT_BLOCKED`，不把 cookie 带去别的
  ///   源；404 或空响应返回 null（视为图还没生成/已删除）；
  /// - 只接受位图 MIME 与对应魔数，拒绝 SVG/HTML/错误页（`IMAGE_INVALID`）；
  /// - 流式读入，超过 [maxChatImageBytes] 立即中止并抛 `IMAGE_TOO_LARGE`。
  Future<Uint8List?> fetchChatImage(
    String path, {
    ChatImageRequest? request,
  }) async {
    if (request?.isCancelled ?? false) {
      throw const StException(StChannel.network, 'CANCELED');
    }
    final normalized = normalizeChatImagePath(path);
    if (normalized == null) {
      throw const StException(StChannel.protocol, 'IMAGE_PATH_BLOCKED');
    }
    final Response<ResponseBody> response;
    try {
      response = await _dio.get<ResponseBody>(
        normalized,
        cancelToken: request?._token,
        options: Options(
          responseType: ResponseType.stream,
          followRedirects: false,
          headers: const {
            'Accept': 'image/avif,image/webp,image/png,image/jpeg,image/gif',
          },
        ),
      );
    } on DioException catch (e) {
      throw _mapDio(e);
    }
    final status = response.statusCode ?? 0;
    final body = response.data;
    if (status == 404) {
      await _discardBody(body);
      return null;
    }
    if (status >= 300 && status < 400) {
      await _discardBody(body);
      throw const StException(StChannel.network, 'REDIRECT_BLOCKED');
    }
    if (status != 200) {
      await _discardBody(body);
      throw StException(
        StChannel.network,
        'HTTP',
        statusCode: status,
        detail: 'chat image',
      );
    }
    final contentType = (response.headers.value('content-type') ?? '')
        .split(';')
        .first
        .trim()
        .toLowerCase();
    if (!_chatImageMimeTypes.contains(contentType)) {
      await _discardBody(body);
      throw StException(
        StChannel.protocol,
        'IMAGE_INVALID',
        detail:
            'content-type: ${contentType.isEmpty ? 'missing' : contentType}',
      );
    }
    final declared =
        int.tryParse(response.headers.value('content-length') ?? '') ?? -1;
    if (declared > maxChatImageBytes) {
      await _discardBody(body);
      throw const StException(StChannel.network, 'IMAGE_TOO_LARGE');
    }
    final bytes = await _readCapped(body, request: request);
    if (bytes == null || bytes.isEmpty) return null;
    if (!_looksLikeRasterImage(bytes)) {
      throw const StException(StChannel.protocol, 'IMAGE_INVALID');
    }
    return bytes;
  }

  Future<Uint8List?> _readCapped(
    ResponseBody? body, {
    ChatImageRequest? request,
  }) {
    if (body == null) return Future.value(null);
    if (request?.isCancelled ?? false) {
      return Future.error(const StException(StChannel.network, 'CANCELED'));
    }
    final builder = BytesBuilder(copy: false);
    final done = Completer<Uint8List?>();
    late final StreamSubscription<List<int>> sub;
    void fail(Object error, [StackTrace? stack]) {
      if (done.isCompleted) return;
      done.completeError(error, stack);
    }

    sub = body.stream.listen(
      (chunk) {
        if (done.isCompleted) return;
        if (request?.isCancelled ?? false) {
          unawaited(sub.cancel());
          fail(const StException(StChannel.network, 'CANCELED'));
          return;
        }
        if (builder.length + chunk.length > maxChatImageBytes) {
          unawaited(sub.cancel());
          fail(const StException(StChannel.network, 'IMAGE_TOO_LARGE'));
          return;
        }
        builder.add(chunk);
      },
      onError: (Object error, StackTrace stack) {
        if (error is DioException) {
          fail(_mapDio(error), stack);
        } else {
          fail(error, stack);
        }
      },
      onDone: () {
        if (done.isCompleted) return;
        done.complete(builder.takeBytes());
      },
      cancelOnError: true,
    );
    if (request != null) {
      unawaited(
        request.whenCancelled.then((_) async {
          if (done.isCompleted) return;
          await sub.cancel();
          fail(const StException(StChannel.network, 'CANCELED'));
        }),
      );
    }
    return done.future;
  }

  Future<void> _discardBody(ResponseBody? body) async {
    if (body == null) return;
    try {
      await body.stream.drain<void>();
    } catch (_) {
      // 丢弃响应体失败不影响已经确定的错误结论。
    }
  }

  bool _looksLikeRasterImage(Uint8List b) {
    if (b.length >= 8 &&
        b[0] == 0x89 &&
        b[1] == 0x50 &&
        b[2] == 0x4E &&
        b[3] == 0x47 &&
        b[4] == 0x0D &&
        b[5] == 0x0A &&
        b[6] == 0x1A &&
        b[7] == 0x0A) {
      return true;
    }
    if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) {
      return true;
    }
    if (b.length >= 6) {
      final head = latin1.decode(b.sublist(0, 6));
      if (head == 'GIF87a' || head == 'GIF89a') return true;
    }
    if (b.length >= 12 &&
        latin1.decode(b.sublist(0, 4)) == 'RIFF' &&
        latin1.decode(b.sublist(8, 12)) == 'WEBP') {
      return true;
    }
    if (b.length >= 12 && latin1.decode(b.sublist(4, 8)) == 'ftyp') {
      final brand = latin1.decode(b.sublist(8, 12));
      if (brand == 'avif' || brand == 'avis') return true;
    }
    return false;
  }

  Future<List<ChatSummary>> characterChats(String avatar) async {
    final text = await _send(
      () => _dio.post<String>(
        '/api/characters/chats',
        data: {'avatar_url': avatar},
        options: Options(contentType: Headers.jsonContentType),
      ),
    );
    final decoded = _tryDecode(text);
    if (decoded is Map && decoded['error'] == true) {
      // SillyTavern 在聊天目录不存在时回 {error:true}；视为空列表。
      return const [];
    }
    if (decoded is! List) {
      throw const StException(
        StChannel.protocol,
        'BAD_RESPONSE',
        detail: 'chats',
      );
    }
    return [
      for (final item in decoded)
        if (item is Map) ChatSummary.fromJson(item.cast<String, Object?>()),
    ];
  }

  /// 读取当前登录账号的 SillyTavern 设置（显示正则脚本、扩展开关等）。
  ///
  /// 只读接口；返回的永远不是另一账号的设置，因为服务端按当前会话身份
  /// 返回。兼容直接设置对象、`{settings: {...}}` 包装，以及 SillyTavern
  /// 1.19 `/api/settings/get` 把设置文件 JSON 原文放在 `settings`（或
  /// `data.settings`）字符串里的真实响应形状。字符串必须是 JSON 对象，
  /// 否则按协议错误处理，避免静默丢掉用户的显示正则配置。
  Future<Map<String, Object?>> settingsGet() async {
    final text = await _send(
      () => _dio.post<String>(
        '/api/settings/get',
        data: const <String, Object?>{},
        options: Options(contentType: Headers.jsonContentType),
      ),
    );
    final decoded = _tryDecode(text);
    if (decoded is! Map) {
      throw const StException(
        StChannel.protocol,
        'BAD_RESPONSE',
        detail: 'settings',
      );
    }
    final map = decoded.cast<String, Object?>();
    final nested = map['settings'];
    if (nested is Map || nested is String) {
      return _decodeSettingsObject(nested);
    }
    final data = map['data'];
    if (data is Map) {
      final wrapped = data['settings'];
      if (wrapped is Map || wrapped is String) {
        return _decodeSettingsObject(wrapped);
      }
    }
    return map;
  }

  /// 读取聊天快照；JSON 解析与模型构建放到临时 isolate，避免卡主线程。
  /// [chat] 是**不含** `.jsonl` 的文件名（SillyTavern 会自己补 `.jsonl`）。
  Future<List<ChatMessage>> chatGet({
    required String avatar,
    required String chat,
  }) async {
    final name = chat.endsWith('.jsonl')
        ? chat.substring(0, chat.length - 6)
        : chat;
    final text = await _send(
      () => _dio.post<String>(
        '/api/chats/get',
        data: {'avatar_url': avatar, 'file_name': name},
        options: Options(contentType: Headers.jsonContentType),
      ),
    );
    return _parseSnapshotInIsolate(text);
  }

  /// 遥控插件挂载点（st-remote-poc 0.1.22，设计稿 §12.3）。
  static const String remotePluginPath = '/api/plugins/st-remote-poc';

  /// 观察电脑状态（`POST observe`，只读，不发任务）。
  Future<RemoteObserve> remoteObserve(RemoteTarget target) async {
    final data = await _postRemote('/observe', {'target': target.toJson()});
    return RemoteObserve.fromJson(data);
  }

  /// 入队一个遥控动作（`POST enqueue`）；同一个 [requestId] 重放是幂等的。
  Future<RemoteJob> remoteEnqueue({
    required RemoteTarget target,
    required String epoch,
    required String requestId,
    required String action,
    String? text,
    FloorRef? ref,
    RemoteTarget? destination,
  }) async {
    final data = await _postRemote('/enqueue', {
      'target': target.toJson(),
      'epoch': epoch,
      'requestId': requestId,
      'action': action,
      'text': ?text,
      if (ref != null) 'ref': ref.toJson(),
      if (destination != null) 'destination': destination.toJson(),
    });
    return RemoteJob.fromJson(data);
  }

  /// 重启后核对待定请求：`{job: null}` 表示电脑端没见过这条请求。
  Future<RemoteJob?> remoteRecoveryStatus({
    required RemoteTarget target,
    required String epoch,
    required String requestId,
  }) async {
    final data = await _postRemote('/recovery-status', {
      'target': target.toJson(),
      'epoch': epoch,
      'requestId': requestId,
    });
    final job = data['job'];
    if (job == null) return null;
    if (job is! Map) {
      throw const StException(
        StChannel.protocol,
        'BAD_RESPONSE',
        detail: 'recovery-status',
      );
    }
    return RemoteJob.fromJson(job.cast<String, Object?>());
  }

  Future<Map<String, Object?>> _postRemote(
    String path,
    Map<String, Object?> body,
  ) async {
    final Response<String> response;
    try {
      response = await _dio.post<String>(
        '$remotePluginPath$path',
        data: body,
        options: Options(contentType: Headers.jsonContentType),
      );
    } on DioException catch (e) {
      throw _mapDio(e);
    }
    final status = response.statusCode ?? 0;
    final text = response.data ?? '';
    final decoded = _tryDecode(text);
    if (status == 200) {
      if (decoded is Map) return decoded.cast<String, Object?>();
      throw StException(
        StChannel.protocol,
        'BAD_RESPONSE',
        statusCode: status,
        detail: _short(text),
      );
    }
    if (status >= 300 && status < 400) {
      throw StException(
        StChannel.network,
        'REDIRECT_BLOCKED',
        statusCode: status,
        detail: _short(response.headers.value('location')),
      );
    }
    // 5xx/408 可能发生在服务端已入队或执行之后；即使错误页恰好是插件式
    // `{"error": ...}` JSON，也不能当作明确拒绝，否则上层会释放阻塞并重发。
    if (status >= 500 || status == 408) {
      throw StException(
        StChannel.network,
        'HTTP',
        statusCode: status,
        detail: _short(text),
      );
    }
    if (decoded is Map && decoded['error'] is String) {
      final code = decoded['error'] as String;
      if (code.isNotEmpty) {
        throw StException(StChannel.protocol, code, statusCode: status);
      }
    }
    if (status == 401) {
      throw StException(
        StChannel.protocol,
        'LOGIN_REQUIRED',
        statusCode: status,
      );
    }
    if (status == 429) {
      throw StException(StChannel.protocol, 'RATE_LIMITED', statusCode: status);
    }
    throw StException(
      StChannel.network,
      'HTTP',
      statusCode: status,
      detail: _short(text),
    );
  }

  Future<String> _send(
    Future<Response<String>> Function() request, {
    bool login = false,
  }) async {
    final Response<String> response;
    try {
      response = await request();
    } on DioException catch (e) {
      throw _mapDio(e);
    }
    final status = response.statusCode ?? 0;
    final text = response.data ?? '';
    if (status == 200 || status == 204) return text;
    if (status >= 300 && status < 400) {
      throw StException(
        StChannel.network,
        'REDIRECT_BLOCKED',
        statusCode: status,
        detail: _short(response.headers.value('location')),
      );
    }
    if (login) {
      if (status == 401 || status == 403) {
        throw StException(
          StChannel.protocol,
          'INVALID_CREDENTIALS',
          statusCode: status,
        );
      }
      if (status == 429) {
        throw StException(
          StChannel.protocol,
          'RATE_LIMITED',
          statusCode: status,
        );
      }
    }
    throw StException(
      StChannel.network,
      'HTTP',
      statusCode: status,
      detail: _short(text),
    );
  }

  StException _mapDio(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return const StException(StChannel.network, 'TIMEOUT');
      case DioExceptionType.cancel:
        return const StException(StChannel.network, 'CANCELED');
      case DioExceptionType.badCertificate:
        return const StException(StChannel.network, 'BAD_CERTIFICATE');
      case DioExceptionType.connectionError:
        return StException(
          StChannel.network,
          'NO_ROUTE',
          detail: _short(e.error?.toString()),
        );
      default:
        return StException(
          StChannel.network,
          'NETWORK',
          detail: _short(e.error?.toString() ?? e.message),
        );
    }
  }

  void close() => _dio.close(force: true);
}

Future<List<ChatMessage>> _parseSnapshotInIsolate(String text) =>
    Isolate.run(() => parseSnapshotJson(text));

Object? _tryDecode(String text) {
  if (text.trim().isEmpty) return null;
  try {
    return jsonDecode(text);
  } on FormatException {
    return null;
  }
}

/// 解析设置响应中的对象或 JSON 原文字符串；畸形响应按 BAD_RESPONSE 抛出。
Map<String, Object?> _decodeSettingsObject(Object? raw) {
  if (raw is Map) {
    return raw.cast<String, Object?>();
  }
  if (raw is String) {
    final decoded = _tryDecode(raw);
    if (decoded is Map) {
      return decoded.cast<String, Object?>();
    }
  }
  throw const StException(
    StChannel.protocol,
    'BAD_RESPONSE',
    detail: 'settings',
  );
}

Object? _jsonField(String text, String key) {
  final decoded = _tryDecode(text);
  return decoded is Map ? decoded[key] : null;
}

String? _short(String? s) {
  if (s == null) return null;
  return s.length > 200 ? '${s.substring(0, 200)}…' : s;
}
