import 'app_db.dart';

/// 服务器主机（只留 host[:port]，去掉协议、路径、查询和任何凭据）。
String serverHostOf(String? baseUrl) {
  if (baseUrl == null || baseUrl.isEmpty) return '未登录';
  final uri = Uri.tryParse(baseUrl);
  if (uri == null || uri.host.isEmpty) return '未登录';
  return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
}

/// 诊断快照：只放版本、平台、主机和计数（设计稿 §10 脱敏要求）。
class DiagnosticsSnapshot {
  const DiagnosticsSnapshot({
    required this.appVersion,
    required this.platform,
    required this.serverHost,
    required this.themeMode,
    required this.stats,
    required this.generatedAt,
  });

  final String appVersion;
  final String platform;
  final String serverHost;
  final String themeMode;
  final AppDbStats stats;
  final DateTime generatedAt;
}

String _two(int v) => v.toString().padLeft(2, '0');

String _stamp(DateTime t) =>
    '${t.year}-${_two(t.month)}-${_two(t.day)} '
    '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';

/// 生成脱敏诊断文本：绝不含聊天正文、cookie、令牌、密码、账号或内网地址。
String buildDiagnosticsText(DiagnosticsSnapshot s) {
  final pending = s.stats.pendingByState.entries.toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  final pendingText = pending.isEmpty
      ? '无'
      : pending.map((e) => '${e.key} ${e.value}').join(' · ');
  return [
    'st-go 诊断信息',
    '时间: ${_stamp(s.generatedAt)}',
    '应用: ${s.appVersion}',
    '平台: ${s.platform}',
    '主题: ${s.themeMode}',
    '服务器: ${s.serverHost}',
    '本地数据: 快照 ${s.stats.snapshots} · 消息 ${s.stats.messages} · '
        '草稿 ${s.stats.drafts} · 键值 ${s.stats.kv}',
    '待定请求: ${s.stats.pendingByState.values.fold<int>(0, (a, b) => a + b)}'
        '（$pendingText）',
    '说明: 不含聊天正文、cookie、令牌或密码。',
  ].join('\n');
}
