import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/core/app_db.dart';
import 'package:st_go/core/diagnostics.dart';

void main() {
  test('serverHostOf 只留主机和端口', () {
    expect(serverHostOf(null), '未登录');
    expect(serverHostOf(''), '未登录');
    expect(serverHostOf('不是地址'), '未登录');
    expect(
      serverHostOf('https://st.example.com:8443/path?x=1'),
      'st.example.com:8443',
    );
    expect(serverHostOf('https://st.example.com/?x=1'), 'st.example.com');
    expect(serverHostOf('http://127.0.0.1:8000'), '127.0.0.1:8000');
  });

  test('buildDiagnosticsText 输出脱敏信息并排序待定请求状态', () {
    final text = buildDiagnosticsText(
      DiagnosticsSnapshot(
        appVersion: '1.0.0+1',
        platform: 'android',
        serverHost: 'st.example.com:8443',
        themeMode: 'dark',
        stats: const AppDbStats(
          snapshots: 3,
          messages: 120,
          kv: 7,
          drafts: 2,
          pendingByState: {'unknown': 1, 'queued': 2},
        ),
        generatedAt: DateTime(2026, 12, 25, 9, 5, 3),
      ),
    );
    expect(text, contains('时间: 2026-12-25 09:05:03'));
    expect(text, contains('应用: 1.0.0+1'));
    expect(text, contains('平台: android'));
    expect(text, contains('主题: dark'));
    expect(text, contains('服务器: st.example.com:8443'));
    expect(text, contains('快照 3 · 消息 120 · 草稿 2 · 键值 7'));
    expect(text, contains('待定请求: 3（queued 2 · unknown 1）'));
    expect(text, contains('不含聊天正文、cookie、令牌或密码'));
  });

  test('没有待定请求时写「无」', () {
    final text = buildDiagnosticsText(
      DiagnosticsSnapshot(
        appVersion: '1.0.0+1',
        platform: 'linux',
        serverHost: '未登录',
        themeMode: 'system',
        stats: const AppDbStats(
          snapshots: 0,
          messages: 0,
          kv: 0,
          drafts: 0,
          pendingByState: {},
        ),
        generatedAt: DateTime(2026, 1, 2, 3, 4, 5),
      ),
    );
    expect(text, contains('待定请求: 0（无）'));
  });
}
