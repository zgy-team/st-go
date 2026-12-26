import 'dart:async';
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

  test('clear 后在途头像不会写回缓存，也不干扰清空后发起的新请求', () async {
    final gates = <Completer<Uint8List?>>[];
    var calls = 0;
    final cache = AvatarCache((_) {
      calls++;
      final gate = Completer<Uint8List?>();
      gates.add(gate);
      return gate.future;
    });

    // 清空前已有在途请求，并验证同头像在途合并。
    final staleFirst = cache.load('alice.png');
    final staleCoalesced = cache.load('alice.png');
    expect(calls, 1);

    cache.clear();
    final fresh = cache.load('alice.png');
    final freshCoalesced = cache.load('alice.png');
    expect(calls, 2, reason: '清空后的新请求不能被旧 in-flight 合并');

    // 旧请求完成时，不能写回旧字节，也不能删除新请求的 in-flight 记录。
    gates[0].complete(Uint8List.fromList([1]));
    expect(await staleFirst, [1]);
    expect(await staleCoalesced, [1]);
    expect(calls, 2);
    final afterStale = cache.load('alice.png');
    expect(calls, 2, reason: '旧请求完成不应影响本次清空后的新 in-flight');

    gates[1].complete(Uint8List.fromList([2]));
    expect(await fresh, [2]);
    expect(await freshCoalesced, [2]);
    expect(await afterStale, [2]);
    expect(await cache.load('alice.png'), [2]);
    expect(calls, 2, reason: '新请求完成后应正常命中');
  });

  test('clear 后旧的拒绝与旧数据都不会污染当前缓存', () async {
    final gates = <Completer<Uint8List?>>[];
    var calls = 0;
    final cache = AvatarCache((a) {
      calls++;
      final gate = Completer<Uint8List?>();
      gates.add(gate);
      return gate.future;
    });

    final staleOk = cache.load('stale.png');
    cache.clear();
    gates[0].complete(Uint8List.fromList([7]));
    expect(await staleOk, [7]);
    final fresh = cache.load('stale.png');
    expect(calls, 2, reason: '清空前的迟到结果不得写回 _done');
    gates[1].complete(Uint8List.fromList([8]));
    expect(await fresh, [8]);

    final staleError = cache.load('error.png');
    cache.clear();
    final freshError = cache.load('error.png');
    expect(calls, 4);
    gates[2].completeError(Exception('old failure'));
    expect(await staleError, isNull);
    final coalesced = cache.load('error.png');
    expect(calls, 4, reason: '旧请求失败不应移除新请求的 in-flight');
    gates[3].complete(Uint8List.fromList([9]));
    expect(await freshError, [9]);
    expect(await coalesced, [9]);
  });
}
