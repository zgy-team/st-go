import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/core/avatar_cache.dart';

void main() {
  test('同一头像只取一次，null 与失败不缓存，空头像不请求', () async {
    var calls = 0;
    final cache = AvatarCache((a) async {
      calls++;
      if (a == 'fail.png') return null;
      if (a == 'err.png') throw Exception('boom');
      return Uint8List.fromList([1]);
    });
    final a = await cache.load('a.png');
    final b = await cache.load('a.png');
    expect(a, [1]);
    expect(b, same(a));
    expect(calls, 1);
    expect(await cache.load('fail.png'), isNull);
    expect(await cache.load('fail.png'), isNull);
    expect(calls, 3);
    expect(await cache.load('err.png'), isNull);
    expect(await cache.load('err.png'), isNull);
    expect(calls, 5);
    expect(await cache.load(''), isNull);
    expect(calls, 5);
  });

  test('超过 limit 丢最旧的，clear 后重新取', () async {
    var calls = 0;
    final cache = AvatarCache((a) async {
      calls++;
      return Uint8List.fromList([a.codeUnitAt(0)]);
    }, limit: 2);
    await cache.load('a');
    await cache.load('b');
    await cache.load('c');
    expect(calls, 3);
    await cache.load('c');
    expect(calls, 3);
    await cache.load('a'); // 已被挤掉
    expect(calls, 4);
    cache.clear();
    await cache.load('c');
    expect(calls, 5);
  });
}
