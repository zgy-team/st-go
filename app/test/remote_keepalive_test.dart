import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/core/remote_keepalive.dart';
import 'package:st_protocol/st_protocol.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(kForegroundChannel);
  late List<MethodCall> calls;

  setUp(() {
    calls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('start → update → stop，相同文案不重复过通道', () async {
    final k = RemoteKeepAlive(idleTimeout: const Duration(seconds: 30));
    await k.acquire('角色 / chat');
    await k.acquire('角色 / chat');
    await k.acquire('第二个 / chat');
    expect(k.running, isTrue);
    expect(calls.map((c) => c.method), ['start', 'update']);
    expect((calls.first.arguments as Map)['text'], '角色 / chat');
    expect((calls[1].arguments as Map)['text'], '第二个 / chat');
    await k.release();
    await k.release();
    expect(k.running, isFalse);
    expect(calls.last.method, 'stop');
    expect(calls.length, 3);
  });

  test('5 分钟没有 touch 自动停服，touch 会续命', () async {
    final k = RemoteKeepAlive(idleTimeout: const Duration(milliseconds: 40));
    await k.acquire('角色 / chat');
    await Future<void>.delayed(const Duration(milliseconds: 25));
    k.touch();
    await Future<void>.delayed(const Duration(milliseconds: 25));
    expect(k.running, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(k.running, isFalse);
    expect(calls.last.method, 'stop');
  });

  test('通道缺失时静默忽略', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    final k = RemoteKeepAlive(idleTimeout: const Duration(milliseconds: 50));
    await k.acquire('角色 / chat');
    expect(k.running, isTrue);
    await k.release();
    expect(k.running, isFalse);
  });

  test('通知文案：优先角色名，找不到退回头像名，聊天去掉 .jsonl', () {
    final chars = [const CharacterCard(avatar: 'Alice.png', name: '爱丽丝')];
    expect(remoteKeepAliveText('Alice.png', '酒馆之夜.jsonl', chars), '爱丽丝 / 酒馆之夜');
    expect(remoteKeepAliveText('Nox.png', 'Main', chars), 'Nox / Main');
  });
}
