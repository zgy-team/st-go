import 'dart:math';

final _random = Random.secure();

/// 32 位小写 hex 的幂等键（设计稿 §12.3）。
String generateRequestId() {
  final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}

final _requestIdPattern = RegExp(r'^[0-9a-f]{32}$');

bool isValidRequestId(String value) => _requestIdPattern.hasMatch(value);
