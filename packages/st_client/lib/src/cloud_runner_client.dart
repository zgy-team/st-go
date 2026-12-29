import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:st_protocol/st_protocol.dart';

/// Cloud Runner 任务状态（v2.0 ADR / runner journal 的精确词表）。
class CloudRunnerJobStates {
  static const queued = 'queued';
  static const claimed = 'claimed';
  static const done = 'done';
  static const blocked = 'blocked';
  static const unknown = 'unknown';

  static const all = {queued, claimed, done, blocked, unknown};

  static bool isTerminal(String state) =>
      state == done || state == blocked || state == unknown;
}

/// Runner 在原生生成并持久化后返回的最小结果。
///
/// 不包含聊天正文、消息摘要或页面快照。
class CloudRunnerJobResult {
  const CloudRunnerJobResult({
    required this.chatCount,
    required this.assistantIndex,
  });

  final int chatCount;
  final int assistantIndex;

  static CloudRunnerJobResult? fromJson(Object? raw) {
    if (raw == null) return null;
    if (raw is! Map) {
      throw const StException(StChannel.protocol, 'BAD_RESPONSE');
    }
    final chatCount = raw['chatCount'];
    final assistantIndex = raw['assistantIndex'];
    if (chatCount is! int ||
        assistantIndex is! int ||
        chatCount < 2 ||
        assistantIndex < 1 ||
        assistantIndex >= chatCount) {
      throw const StException(StChannel.protocol, 'BAD_RESPONSE');
    }
    return CloudRunnerJobResult(
      chatCount: chatCount,
      assistantIndex: assistantIndex,
    );
  }
}

class CloudRunnerJobStep {
  const CloudRunnerJobStep({
    required this.state,
    required this.time,
    required this.reason,
  });

  final String state;
  final int time;
  final String reason;

  static CloudRunnerJobStep fromJson(Object? raw) {
    if (raw is! Map) {
      throw const StException(StChannel.protocol, 'BAD_RESPONSE');
    }
    final state = raw['state'];
    final time = raw['time'];
    final reason = raw['reason'];
    if (state is! String ||
        !CloudRunnerJobStates.all.contains(state) ||
        time is! int ||
        time <= 0 ||
        reason is! String) {
      throw const StException(StChannel.protocol, 'BAD_RESPONSE');
    }
    return CloudRunnerJobStep(state: state, time: time, reason: reason);
  }
}

/// Runner 任务的安全投影：只保留 id/状态/时间/受控 reason/最小结果。
///
/// 即使网关响应包含请求正文或内部字段，本类型也不保存、不记录、不展示。
class CloudRunnerJob {
  const CloudRunnerJob({
    required this.id,
    required this.state,
    required this.created,
    required this.updated,
    required this.reason,
    required this.steps,
    this.result,
  });

  final String id;
  final String state;
  final int created;
  final int updated;
  final String reason;
  final List<CloudRunnerJobStep> steps;
  final CloudRunnerJobResult? result;

  bool get isTerminal => CloudRunnerJobStates.isTerminal(state);

  static final _reasonPattern = RegExp(r'^[a-z][a-z0-9_.-]{1,63}$');

  static CloudRunnerJob fromJson(Object? raw) {
    if (raw is! Map) {
      throw const StException(StChannel.protocol, 'BAD_RESPONSE');
    }
    final protocolVersion = raw['protocolVersion'];
    final id = raw['id'];
    final action = raw['action'];
    final state = raw['state'];
    final created = raw['created'];
    final updated = raw['updated'];
    final reason = raw['reason'];
    final rawSteps = raw['steps'];
    if (protocolVersion != 1 ||
        id is! String ||
        !isValidRequestId(id) ||
        action != RemoteActions.send ||
        state is! String ||
        !CloudRunnerJobStates.all.contains(state) ||
        created is! int ||
        created <= 0 ||
        updated is! int ||
        updated < created ||
        reason is! String ||
        (reason.isNotEmpty && !_reasonPattern.hasMatch(reason)) ||
        rawSteps is! List ||
        rawSteps.isEmpty ||
        rawSteps.length > 64) {
      throw const StException(StChannel.protocol, 'BAD_RESPONSE');
    }
    final steps = rawSteps.map(CloudRunnerJobStep.fromJson).toList();
    final result = CloudRunnerJobResult.fromJson(raw['result']);
    if (state == CloudRunnerJobStates.done && result == null) {
      throw const StException(StChannel.protocol, 'BAD_RESPONSE');
    }
    return CloudRunnerJob(
      id: id,
      state: state,
      created: created,
      updated: updated,
      reason: reason,
      steps: List.unmodifiable(steps),
      result: result,
    );
  }
}

/// 云执行端（Cloud Runner S1 网关）纯 Dart 客户端。
///
/// - 仅允许 HTTPS；明文 HTTP 仅允许本机回环地址，与 Runner 网关约束一致；
/// - Bearer token 只放进发往配置源的 Authorization 头，不进入 URL、异常 detail
///   或任务模型；跨源重定向一律不跟随；
/// - 提交使用调用方给定的幂等 requestId；客户端不会自动生成、重试或换端重发。
class CloudRunnerClient {
  CloudRunnerClient({required String baseUrl, required String token, Dio? dio})
    : baseUrl = normalizeBaseUrl(baseUrl),
      _token = _validateToken(token),
      _dio = dio ?? Dio() {
    final uri = Uri.parse(this.baseUrl);
    if (uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      throw const StException(
        StChannel.protocol,
        'INVALID_MESSAGE',
        detail: 'runner baseUrl',
      );
    }
    if (uri.scheme != 'https' &&
        !(uri.scheme == 'http' && isLoopbackHost(uri.host))) {
      throw const StException(StChannel.network, 'INSECURE_HTTP');
    }
    _dio.options = _dio.options.copyWith(
      baseUrl: this.baseUrl,
      validateStatus: (_) => true,
      followRedirects: false,
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 20),
      sendTimeout: const Duration(seconds: 20),
      responseType: ResponseType.bytes,
      headers: {..._dio.options.headers, 'Accept': 'application/json'},
    );
  }

  final String baseUrl;
  final String _token;
  final Dio _dio;

  static String normalizeBaseUrl(String raw) {
    var value = raw.trim();
    if (value.isEmpty) return '';
    if (!value.startsWith('http://') && !value.startsWith('https://')) {
      value = 'https://$value';
    }
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  static bool isLoopbackHost(String host) {
    final value = host.toLowerCase();
    if (value == 'localhost' || value == '::1' || value == '[::1]') return true;
    final parts = value.split('.');
    if (parts.length != 4) return false;
    for (final part in parts) {
      if (part.isEmpty) return false;
      final number = int.tryParse(part);
      if (number == null || number < 0 || number > 255) return false;
    }
    return parts[0] == '127';
  }

  static String _validateToken(String token) {
    if (token.length < 16 || RegExp(r'\s').hasMatch(token)) {
      throw const StException(
        StChannel.protocol,
        'RUNNER_UNAUTHORIZED',
        detail: 'runner token',
      );
    }
    return token;
  }

  static void _validateRequestId(String requestId) {
    if (!isValidRequestId(requestId)) {
      throw const StException(
        StChannel.protocol,
        'INVALID_MESSAGE',
        detail: 'requestId',
      );
    }
  }

  static final _avatarPattern = RegExp(
    r'^[A-Za-z0-9][A-Za-z0-9 ._-]{0,198}\.png$',
  );
  static final _unsafeChatPattern = RegExp(r'[/\\\u0000-\u001f\u007f]');

  static void _validateTarget(RemoteTarget target) {
    final avatar = target.avatar;
    final chat = target.chat;
    if (!_avatarPattern.hasMatch(avatar) || avatar.contains('..')) {
      throw const StException(
        StChannel.protocol,
        'INVALID_MESSAGE',
        detail: 'target.avatar',
      );
    }
    if (chat.isEmpty ||
        chat.length > 240 ||
        chat.trim() != chat ||
        chat == '.' ||
        chat == '..' ||
        _unsafeChatPattern.hasMatch(chat)) {
      throw const StException(
        StChannel.protocol,
        'INVALID_MESSAGE',
        detail: 'target.chat',
      );
    }
  }

  static final _safeCode = RegExp(r'^[a-z][a-z0-9_.-]{1,63}$');
  static const _maxResponseBytes = 1024 * 1024;

  Future<String> _send(
    String method,
    String path, {
    Object? body,
    bool authenticated = true,
    bool jobScoped = false,
  }) async {
    final Response<List<int>> response;
    try {
      response = await _dio.request<List<int>>(
        path,
        data: body == null ? null : jsonEncode(body),
        options: Options(
          method: method,
          headers: {
            if (authenticated) 'Authorization': 'Bearer $_token',
            if (body != null) 'Content-Type': 'application/json',
          },
        ),
      );
    } on DioException catch (e) {
      throw _mapDio(e);
    }
    final responseBytes = response.data ?? const <int>[];
    final status = response.statusCode ?? 0;
    if (status >= 300 && status < 400) {
      throw const StException(StChannel.network, 'REDIRECT_BLOCKED');
    }
    if (responseBytes.length > _maxResponseBytes) {
      if (status >= 200 && status < 300) {
        throw const StException(StChannel.protocol, 'BAD_RESPONSE');
      }
      // Never parse an oversized error body; keep only the status mapping.
      return _throwHttp(status, null, jobScoped: jobScoped);
    }
    final String responseText;
    try {
      responseText = utf8.decode(responseBytes);
    } on FormatException {
      if (status >= 200 && status < 300) {
        throw const StException(StChannel.protocol, 'BAD_RESPONSE');
      }
      return _throwHttp(status, null, jobScoped: jobScoped);
    }
    if (status >= 200 && status < 300) {
      return responseText;
    }
    String? code;
    try {
      final decoded = jsonDecode(responseText);
      if (decoded is Map && decoded['error'] is Map) {
        final rawCode = (decoded['error'] as Map)['code'];
        if (rawCode is String && _safeCode.hasMatch(rawCode)) {
          code = rawCode;
        }
      }
    } on Object {
      code = null;
    }
    return _throwHttp(status, code, jobScoped: jobScoped);
  }

  Never _throwHttp(int status, String? code, {required bool jobScoped}) {
    if (status == 401 || status == 403) {
      throw StException(
        StChannel.protocol,
        'RUNNER_UNAUTHORIZED',
        statusCode: status,
        detail: code,
      );
    }
    if (status == 404 && jobScoped) {
      throw StException(
        StChannel.protocol,
        'RUNNER_JOB_NOT_FOUND',
        statusCode: status,
        detail: code,
      );
    }
    if (status == 409) {
      throw StException(
        StChannel.protocol,
        'REQUEST_CONFLICT',
        statusCode: status,
        detail: code,
      );
    }
    if (status == 400 || status == 413 || status == 415 || status == 422) {
      throw StException(
        StChannel.protocol,
        'INVALID_MESSAGE',
        statusCode: status,
        detail: code,
      );
    }
    throw StException(
      StChannel.network,
      'HTTP',
      statusCode: status,
      detail: code,
    );
  }

  Map<String, Object?> _decodeObject(String text) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) return decoded.cast<String, Object?>();
    } on Object {
      // fall through
    }
    throw const StException(StChannel.protocol, 'BAD_RESPONSE');
  }

  StException _mapDio(DioException e) {
    switch (e.type) {
      case DioExceptionType.badResponse:
        if (e.response != null &&
            (e.response!.statusCode ?? 0) >= 300 &&
            (e.response!.statusCode ?? 0) < 400) {
          return const StException(StChannel.network, 'REDIRECT_BLOCKED');
        }
        return StException(StChannel.network, 'NETWORK', detail: e.type.name);
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return const StException(StChannel.network, 'TIMEOUT');
      case DioExceptionType.cancel:
        return const StException(StChannel.network, 'CANCELED');
      case DioExceptionType.badCertificate:
        return const StException(StChannel.network, 'BAD_CERTIFICATE');
      case DioExceptionType.connectionError:
        return const StException(StChannel.network, 'NO_ROUTE');
      default:
        return StException(StChannel.network, 'NETWORK', detail: e.type.name);
    }
  }

  /// 只读存活探测，不携带 Bearer token。
  Future<bool> health() async {
    final text = await _send('GET', '/healthz', authenticated: false);
    final decoded = _decodeObject(text);
    if (decoded['ok'] != true) {
      throw const StException(StChannel.protocol, 'BAD_RESPONSE');
    }
    return true;
  }

  /// 提交（或幂等重放）一个 `send` 任务。
  Future<CloudRunnerJob> enqueueSend({
    required String requestId,
    required RemoteTarget target,
    required String text,
  }) async {
    _validateRequestId(requestId);
    _validateTarget(target);
    final invalid = validateSendText(text);
    if (invalid != null) {
      throw const StException(
        StChannel.protocol,
        'INVALID_MESSAGE',
        detail: 'payload.text',
      );
    }
    final textResponse = await _send(
      'POST',
      '/v1/jobs',
      body: {
        'requestId': requestId,
        'executionRoute': 'cloud',
        'action': RemoteActions.send,
        'target': target.toJson(),
        'payload': {'text': text},
      },
    );
    final decoded = _decodeObject(textResponse);
    return CloudRunnerJob.fromJson(decoded['job']);
  }

  Future<CloudRunnerJob> getJob(String requestId) async {
    _validateRequestId(requestId);
    final text = await _send('GET', '/v1/jobs/$requestId', jobScoped: true);
    final decoded = _decodeObject(text);
    final job = CloudRunnerJob.fromJson(decoded['job']);
    if (job.id != requestId) {
      throw const StException(StChannel.protocol, 'BAD_RESPONSE');
    }
    return job;
  }

  Future<List<CloudRunnerJob>> listJobs({int limit = 50}) async {
    if (limit < 1 || limit > 100) {
      throw const StException(
        StChannel.protocol,
        'INVALID_MESSAGE',
        detail: 'limit',
      );
    }
    final text = await _send('GET', '/v1/jobs?limit=$limit');
    final decoded = _decodeObject(text);
    final rawJobs = decoded['jobs'];
    if (rawJobs is! List || rawJobs.length > limit) {
      throw const StException(StChannel.protocol, 'BAD_RESPONSE');
    }
    return [for (final raw in rawJobs) CloudRunnerJob.fromJson(raw)];
  }

  void close() => _dio.close(force: true);
}
