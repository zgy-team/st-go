import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/core/retry.dart';

void main() {
  test('重试等待按 2s→4s→8s→16s→20s 封顶', () {
    expect(retryBackoff(0), const Duration(seconds: 2));
    expect(retryBackoff(1), const Duration(seconds: 4));
    expect(retryBackoff(2), const Duration(seconds: 8));
    expect(retryBackoff(3), const Duration(seconds: 16));
    expect(retryBackoff(4), const Duration(seconds: 20));
    expect(retryBackoff(5), const Duration(seconds: 20));
    expect(retryBackoff(100), const Duration(seconds: 20));
  });

  test('负数按第 0 次处理', () {
    expect(retryBackoff(-1), const Duration(seconds: 2));
  });
}
