import 'dart:convert';

/// 32 位溢出乘法（等价 JS `Math.imul`）。
int _imul(int a, int b) {
  final ah = (a >> 16) & 0xffff;
  final al = a & 0xffff;
  final bh = (b >> 16) & 0xffff;
  final bl = b & 0xffff;
  final high = (ah * bl + al * bh) << 16;
  return ((al * bl) + high) & 0xffffffff;
}

int _ushr(int value, int shift) => (value & 0xffffffff) >>> shift;

/// 逐位复刻 st-remote-poc extension/display.js 的 `digest`（14 位 hex）。
/// 输入为 String 时直接散列；否则按 JSON 序列化后散列（对齐 JS `JSON.stringify`）。
String digest(Object? value) {
  final text = value is String ? value : jsonEncode(value);
  var h1 = 0xdeadbeef;
  var h2 = 0x41c6ce57;
  for (final code in text.codeUnits) {
    h1 = _imul(h1 ^ code, 2654435761);
    h2 = _imul(h2 ^ code, 1597334677);
  }
  h1 =
      (_imul(h1 ^ _ushr(h1, 16), 2246822507) ^
          _imul(h2 ^ _ushr(h2, 13), 3266489909)) &
      0xffffffff;
  h2 =
      (_imul(h2 ^ _ushr(h2, 16), 2246822507) ^
          _imul(h1 ^ _ushr(h1, 13), 3266489909)) &
      0xffffffff;
  final result = 4294967296 * (2097151 & h2) + (h1 & 0xffffffff);
  return result.toRadixString(16).padLeft(14, '0');
}

/// contentVersion = digest([mes, name, extra.type]).
String contentVersion({required String mes, String? name, String? type}) =>
    digest([mes, name ?? '', type ?? '']);
