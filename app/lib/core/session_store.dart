import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:st_protocol/st_protocol.dart';

/// 存本地的登录会话：服务器地址、账号、cookie + csrf（[SillyTavernClient.exportSession]）。
/// 密码本身不落盘。
class StoredSession {
  const StoredSession({
    required this.baseUrl,
    required this.handle,
    required this.client,
    this.sessionId,
  });

  final String baseUrl;
  final String handle;
  final Map<String, Object?> client;

  /// 每次成功写入会话时生成的随机标识；注销标记据此只作废它对应的旧会话。
  final String? sessionId;

  Map<String, Object?> toJson() => {
    'base_url': baseUrl,
    'handle': handle,
    'client': client,
    if (sessionId != null) 'session_id': sessionId,
  };

  static StoredSession? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final baseUrl = raw['base_url'];
    final handle = raw['handle'];
    final client = raw['client'];
    if (baseUrl is! String || baseUrl.isEmpty) return null;
    if (handle is! String || handle.isEmpty) return null;
    if (client is! Map) return null;
    final sessionId = raw['session_id'];
    return StoredSession(
      baseUrl: baseUrl,
      handle: handle,
      client: client.cast<String, Object?>(),
      sessionId: sessionId is String && sessionId.isNotEmpty ? sessionId : null,
    );
  }
}

/// 平台安全存储的最小抽象，便于测试安全存储失败时不回退明文。
abstract class SecureKeyValueStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class FlutterSecureKeyValueStore implements SecureKeyValueStore {
  const FlutterSecureKeyValueStore([
    FlutterSecureStorage secure = const FlutterSecureStorage(),
  ]) : _secure = secure;

  final FlutterSecureStorage _secure;

  @override
  Future<String?> read(String key) => _secure.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _secure.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _secure.delete(key: key);
}

/// 会话持久化：只写系统安全存储（Android Keystore / iOS Keychain / 桌面 keyring）。
///
/// 安全存储失败时绝不静默写明文文件；旧版本留在 `session.json` 的明文会话
/// 只在能成功迁移进安全存储后删除，否则保持原样且不激活它。
class SessionStore {
  SessionStore({
    SecureKeyValueStore? secure,
    Future<Directory> Function()? supportDirectory,
  }) : _secure = secure ?? const FlutterSecureKeyValueStore(),
       _supportDirectory = supportDirectory ?? getApplicationSupportDirectory;

  static const _key = 'stgo.session.v1';
  static const _recentServersKey = 'stgo.recent_servers.v1';
  static const _logoutMarkerName = 'logout.marker';
  static int _sessionIdSeq = 0;

  /// 登录页只保留最近用过的服务器地址（不带账号或凭据），最多 5 条。
  static const int maxRecentServers = 5;

  final SecureKeyValueStore _secure;
  final Future<Directory> Function() _supportDirectory;

  bool _busy = false;
  final List<Completer<void>> _waiters = [];

  /// 会话持久化变更串行执行：注销的删除与紧随其后的新登录写入不会乱序。
  Future<T> _serialized<T>(Future<T> Function() action) async {
    if (_busy) {
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future;
    } else {
      _busy = true;
    }
    try {
      return await action();
    } finally {
      if (_waiters.isNotEmpty) {
        _waiters.removeAt(0).complete();
      } else {
        _busy = false;
      }
    }
  }

  String _newSessionId() =>
      '${DateTime.now().microsecondsSinceEpoch}-${_sessionIdSeq++}-'
      '${identityHashCode(Object())}';

  Future<StoredSession> save(StoredSession session) {
    return _serialized(() async {
      final saved = StoredSession(
        baseUrl: session.baseUrl,
        handle: session.handle,
        client: session.client,
        sessionId: session.sessionId ?? _newSessionId(),
      );
      final raw = jsonEncode(saved.toJson());
      try {
        await _secure.write(_key, raw);
      } on Object catch (e) {
        throw StException(
          StChannel.storage,
          'SECURE_STORAGE_UNAVAILABLE',
          detail: e.runtimeType.toString(),
        );
      }
      // 新会话已经写入：旧版明文副本与上次注销留下的标记都不再生效。
      try {
        final file = await _legacyFile();
        if (await file.exists()) await file.delete();
      } on Object {
        // 清理旧文件失败不影响已成功写入的安全存储。
      }
      try {
        final marker = await _logoutMarker();
        if (await marker.exists()) await marker.delete();
      } on Object {
        // 注销标记带旧 sessionId，新会话不会因残留标记被误作废。
      }
      return saved;
    });
  }

  Future<StoredSession?> load() {
    return _serialized(() async {
      String? raw;
      try {
        raw = await _secure.read(_key);
      } on Object {
        // 安全存储不可用：不读取、不激活任何明文回退会话。
        return null;
      }
      File marker;
      try {
        marker = await _logoutMarker();
      } on Object {
        // 无法核实注销标记时宁可保持未登录，也不冒险激活旧凭据。
        return null;
      }
      var markerExists = false;
      Map<String, Object?>? tombstone;
      try {
        markerExists = await marker.exists();
        if (markerExists) {
          final decoded = jsonDecode(await marker.readAsString());
          if (decoded is Map) tombstone = decoded.cast<String, Object?>();
        }
      } on Object {
        // 标记存在但无法读取时按“已注销”处理，绝不碰运气恢复旧会话。
        markerExists = true;
        tombstone = null;
      }
      if (markerExists) {
        final retired = tombstone?['retired'];
        final token = _sessionToken(raw);
        if (raw == null ||
            tombstone == null ||
            retired == 'any' ||
            retired == token) {
          final removed = await _deletePersistedSession();
          if (removed) {
            try {
              await marker.delete();
            } on Object {
              // 标记残留但凭据已删，下次加载仍不会激活任何会话。
            }
          }
          return null;
        }
        // 标记属于更早的会话（新登录已写入新 sessionId）：清掉过期标记。
        try {
          await marker.delete();
        } on Object {
          // 忽略：下面的正常读取只认与标记匹配的旧 token。
        }
      }
      if (raw == null) return _migrateLegacy();
      try {
        return StoredSession.fromJson(jsonDecode(raw));
      } on Object {
        return null;
      }
    });
  }

  String _sessionToken(String? raw) {
    if (raw == null) return 'legacy';
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final id = decoded['session_id'];
        if (id is String && id.isNotEmpty) return id;
      }
    } on Object {
      // 损坏的旧记录没有可用 sessionId，按旧版会话处理。
    }
    return 'legacy';
  }

  /// 读取最近成功登录过的服务器地址；损坏或安全存储不可用时回退空列表。
  Future<List<String>> loadRecentServers() {
    return _serialized(() async {
      try {
        return await _readRecentServers();
      } on Object {
        return const [];
      }
    });
  }

  /// 读取最近服务器列表；安全存储读失败向上抛，供写操作中止而不是覆盖旧值。
  Future<List<String>> _readRecentServers() async {
    final raw = await _secure.read(_recentServersKey);
    if (raw == null) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final result = <String>[];
      for (final value in decoded) {
        if (value is! String) continue;
        final server = value.trim();
        if (server.isEmpty || result.contains(server)) continue;
        result.add(server);
        if (result.length >= maxRecentServers) break;
      }
      return result;
    } on Object {
      return const [];
    }
  }

  /// 记下成功登录的服务器地址（仅地址，不写账号/密码/Cookie），最近在前、去重。
  ///
  /// 只写安全存储，不触碰旧版明文 `session.json`。写入失败向上抛，登录流程
  /// 可忽略该辅助信息失败，不影响已经保存的会话。读取失败同样向上抛，
  /// 避免安全存储暂时不可读时用不完整的列表覆盖旧记录。
  Future<void> rememberServer(String baseUrl) {
    final server = baseUrl.trim();
    if (server.isEmpty) return Future<void>.value();
    return _serialized(() async {
      final current = await _readRecentServers();
      final next = <String>[server, ...current.where((item) => item != server)];
      if (next.length > maxRecentServers) {
        next.removeRange(maxRecentServers, next.length);
      }
      await _secure.write(_recentServersKey, jsonEncode(next));
    });
  }

  /// 旧版明文 `session.json`：仅当成功写入安全存储并删除旧文件后才返回会话。
  Future<StoredSession?> _migrateLegacy() async {
    final File file;
    try {
      file = await _legacyFile();
      if (!await file.exists()) return null;
      final raw = await file.readAsString();
      final parsed = StoredSession.fromJson(jsonDecode(raw));
      if (parsed == null) return null;
      await _secure.write(_key, raw);
      await file.delete();
      return parsed;
    } on Object {
      // 迁移失败：保留旧文件供诊断/后续重试，但不把明文会话激活为已登录。
      return null;
    }
  }

  Future<void> clear({String? retireSessionId}) {
    return _serialized(() async {
      String? raw;
      var readFailed = false;
      try {
        raw = await _secure.read(_key);
      } on Object {
        readFailed = true;
      }
      final retired =
          retireSessionId ?? (readFailed ? 'any' : _sessionToken(raw));
      if (retireSessionId != null) {
        if (readFailed) {
          // 无法确认当前持久化的是哪一会话：只给旧 token 留墓碑，
          // 不删除未经验证的凭据，更不能误删刚写入的新账号。
          try {
            final marker = await _logoutMarker();
            await marker.writeAsString(
              jsonEncode({'retired': retired}),
              flush: true,
            );
          } on Object {
            // 下方仍明确报告清理失败。
          }
          throw const StException(
            StChannel.storage,
            'SECURE_STORAGE_UNAVAILABLE',
            detail: 'logout',
          );
        }
        if (raw != null && _sessionToken(raw) != retired) {
          // 等待注销期间已有新会话安全落盘：旧注销不得删除或墓碑化新账号。
          return;
        }
      }
      try {
        final marker = await _logoutMarker();
        // 先落无凭据的注销标记再删除：删除失败或进程被杀也不会让旧会话复活。
        await marker.writeAsString(
          jsonEncode({'retired': retired}),
          flush: true,
        );
      } on Object {
        // 标记写失败时仍尝试真正删除；若两者都失败会在下面明确报错。
      }
      final removed = await _deletePersistedSession();
      if (!removed) {
        throw const StException(
          StChannel.storage,
          'SECURE_STORAGE_UNAVAILABLE',
          detail: 'logout',
        );
      }
      try {
        final marker = await _logoutMarker();
        if (await marker.exists()) await marker.delete();
      } on Object {
        // 凭据已删除；残留标记只会让下次启动保持未登录且再次清理。
      }
    });
  }

  Future<bool> _deletePersistedSession() async {
    var ok = true;
    try {
      await _secure.delete(_key);
    } on Object {
      ok = false;
    }
    try {
      final file = await _legacyFile();
      if (await file.exists()) await file.delete();
    } on Object {
      ok = false;
    }
    return ok;
  }

  Future<File> _logoutMarker() async {
    final dir = await _supportDirectory();
    return File(p.join(dir.path, _logoutMarkerName));
  }

  Future<File> _legacyFile() async {
    final dir = await _supportDirectory();
    return File(p.join(dir.path, 'session.json'));
  }
}
