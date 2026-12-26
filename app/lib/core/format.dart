import 'package:characters/characters.dart';

/// 时间/文本小工具（不引 intl，减少依赖）。
String formatDateTime(int ms) {
  if (ms <= 0) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
}

String firstChar(String s) {
  final t = s.trim();
  if (t.isEmpty) return '?';
  // 头像首字按用户感知的字符簇截断：避免把 emoji 代理对、旗帜或 ZWJ 序列
  // 截成孤立代理项/半个字素簇。
  return t.characters.first;
}
