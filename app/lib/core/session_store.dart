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
  });

  final String baseUrl;
  final String handle;
  final Map<String, Object?> client;

  Map<String, Object?> toJson() => {
    'base_url': baseUrl,
    'handle': handle,
    'client': client,
  };

  static StoredSession? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final baseUrl = raw['base_url'];
    final handle = raw['handle'];
    final client = raw['client'];
    if (baseUrl is! String || baseUrl.isEmpty) return null;
    if (handle is! String || handle.isEmpty) return null;
    if (client is! Map) return null;
    return StoredSession(
      baseUrl: baseUrl,
      handle: handle,
      client: client.cast<String, Object?>(),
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

  /// 登录页只保留最近用过的服务器地址（不带账号或凭据），最多 5 条。
  static const int maxRecentServers = 5;

  final SecureKeyValueStore _secure;
  final Future<Directory> Function() _supportDirectory;

  Future<void> save(StoredSession session) async {
    final raw = jsonEncode(session.toJson());
    try {
      await _secure.write(_key, raw);
    } on Object catch (e) {
      throw StException(
        StChannel.storage,
        'SECURE_STORAGE_UNAVAILABLE',
        detail: e.runtimeType.toString(),
      );
    }
    // 安全存储已写入成功，删除旧版明文副本，避免凭据残留。
    try {
      final file = await _legacyFile();
      if (await file.exists()) await file.delete();
    } on Object {
      // 清理旧文件失败不影响已成功写入的安全存储。
    }
  }

  Future<StoredSession?> load() async {
    String? raw;
    try {
      raw = await _secure.read(_key);
    } on Object {
      // 安全存储不可用：不读取、不激活任何明文回退会话。
      return null;
    }
    if (raw == null) return _migrateLegacy();
    try {
      return StoredSession.fromJson(jsonDecode(raw));
    } on Object {
      return null;
    }
  }

  /// 读取最近成功登录过的服务器地址；损坏或安全存储不可用时回退空列表。
  Future<List<String>> loadRecentServers() async {
    String? raw;
    try {
      raw = await _secure.read(_recentServersKey);
    } on Object {
      return const [];
    }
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
  /// 可忽略该辅助信息失败，不影响已经保存的会话。
  Future<void> rememberServer(String baseUrl) async {
    final server = baseUrl.trim();
    if (server.isEmpty) return;
    final current = await loadRecentServers();
    final next = <String>[server, ...current.where((item) => item != server)];
    if (next.length > maxRecentServers) {
      next.removeRange(maxRecentServers, next.length);
    }
    await _secure.write(_recentServersKey, jsonEncode(next));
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

  Future<void> clear() async {
    try {
      await _secure.delete(_key);
    } on Object {
      // 继续尝试清理旧版明文文件。
    }
    try {
      final file = await _legacyFile();
      if (await file.exists()) await file.delete();
    } on Object {
      // 忽略：没有可清理的旧文件。
    }
  }

  Future<File> _legacyFile() async {
    final dir = await _supportDirectory();
    return File(p.join(dir.path, 'session.json'));
  }
}
