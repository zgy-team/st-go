import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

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
    if (baseUrl is! String || handle is! String || client is! Map) return null;
    return StoredSession(
      baseUrl: baseUrl,
      handle: handle,
      client: client.cast<String, Object?>(),
    );
  }
}

/// 会话持久化：优先走系统安全存储（Android Keystore），不可用时退回应用私有文件。
class SessionStore {
  const SessionStore({FlutterSecureStorage? secure})
    : _secure = secure ?? const FlutterSecureStorage();

  static const _key = 'stgo.session.v1';
  final FlutterSecureStorage _secure;

  Future<void> save(StoredSession session) async {
    final raw = jsonEncode(session.toJson());
    try {
      await _secure.write(key: _key, value: raw);
      return;
    } on Object {
      // 桌面缺 keyring / 插件不可用时走文件回退。
    }
    final file = await _fallbackFile();
    await file.writeAsString(raw, flush: true);
    await _restrictPermissions(file);
  }

  /// 回退文件里有会话 cookie：POSIX 下只给自己读写（0600）；Windows 靠用户目录 ACL。
  Future<void> _restrictPermissions(File file) async {
    if (!Platform.isLinux && !Platform.isMacOS && !Platform.isAndroid) return;
    try {
      await Process.run('chmod', ['600', file.path]);
    } on Object {
      // 没有 chmod 可用时保持原状，不阻断登录。
    }
  }

  Future<StoredSession?> load() async {
    String? raw;
    try {
      raw = await _secure.read(key: _key);
    } on Object {
      raw = null;
    }
    if (raw == null) {
      final file = await _fallbackFile();
      if (await file.exists()) raw = await file.readAsString();
    }
    if (raw == null) return null;
    try {
      return StoredSession.fromJson(jsonDecode(raw));
    } on Object {
      return null;
    }
  }

  Future<void> clear() async {
    try {
      await _secure.delete(key: _key);
    } on Object {
      // 忽略：清文件兜底。
    }
    final file = await _fallbackFile();
    if (await file.exists()) await file.delete();
  }

  Future<File> _fallbackFile() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'session.json'));
  }
}
