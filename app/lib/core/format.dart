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
  return t.substring(0, 1);
}
