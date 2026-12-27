import 'dart:async';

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

  test('start 通道拒绝不留下幽灵运行态，同文案可重试启动', () async {
    var failStart = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'start' && failStart) {
            failStart = false;
            throw PlatformException(code: 'UNAVAILABLE', message: 'system');
          }
          return null;
        });
    final k = RemoteKeepAlive(idleTimeout: const Duration(seconds: 30));
    try {
      await k.acquire('角色 / chat');
      expect(k.running, isFalse);
      expect(k.label, isNull);
      await k.acquire('角色 / chat');
      expect(k.running, isTrue);
      expect(k.label, '角色 / chat');
      expect(calls.map((c) => c.method), ['start', 'start']);
    } finally {
      await k.release();
    }
  });

  test('update 通道失败保留旧通知，恢复后同文案可重试更新', () async {
    var failUpdate = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'update' && failUpdate) {
            failUpdate = false;
            throw PlatformException(code: 'UNAVAILABLE', message: 'system');
          }
          return null;
        });
    final k = RemoteKeepAlive(idleTimeout: const Duration(seconds: 30));
    try {
      await k.acquire('旧名字 / chat');
      await k.acquire('新名字 / chat');
      expect(k.running, isTrue);
      expect(k.label, '旧名字 / chat');
      await k.acquire('新名字 / chat');
      expect(k.label, '新名字 / chat');
      expect(calls.map((c) => c.method), ['start', 'update', 'update']);
      expect((calls.last.arguments as Map)['text'], '新名字 / chat');
    } finally {
      await k.release();
    }
  });

  test('start 失败时已有较新请求，继续对齐而不是停在幽灵状态', () async {
    final started = Completer<void>();
    final finishFirst = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'start' && calls.length == 1) {
            started.complete();
            await finishFirst.future;
            throw PlatformException(code: 'UNAVAILABLE', message: 'system');
          }
          return null;
        });
    final k = RemoteKeepAlive(idleTimeout: const Duration(seconds: 30));
    try {
      final first = k.acquire('旧请求 / chat');
      await started.future;
      final second = k.acquire('新请求 / chat');
      finishFirst.complete();
      await Future.wait([first, second]);
      expect(k.running, isTrue);
      expect(k.label, '新请求 / chat');
      expect(calls.map((c) => c.method), ['start', 'start']);
      expect((calls.last.arguments as Map)['text'], '新请求 / chat');
    } finally {
      await k.release();
    }
  });

  test('start 失败期间 release 后重新 acquire 同文案，仍会重试启动', () async {
    final started = Completer<void>();
    final finishFirst = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'start' && calls.length == 1) {
            started.complete();
            await finishFirst.future;
            throw PlatformException(code: 'UNAVAILABLE', message: 'system');
          }
          return null;
        });
    final k = RemoteKeepAlive(idleTimeout: const Duration(seconds: 30));
    try {
      final first = k.acquire('角色 / chat');
      await started.future;
      final released = k.release();
      final retried = k.acquire('角色 / chat');
      finishFirst.complete();
      await Future.wait([first, released, retried]);
      expect(k.running, isTrue);
      expect(k.label, '角色 / chat');
      expect(calls.map((c) => c.method), ['start', 'start']);
    } finally {
      await k.release();
    }
  });

  test('stop 失败期间出现新 acquire，继续更新到新文案', () async {
    final stopStarted = Completer<void>();
    final finishStop = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'stop' &&
              calls.where((c) => c.method == 'stop').length == 1) {
            stopStarted.complete();
            await finishStop.future;
            throw PlatformException(code: 'UNAVAILABLE', message: 'system');
          }
          return null;
        });
    final k = RemoteKeepAlive(idleTimeout: const Duration(seconds: 30));
    try {
      await k.acquire('角色 / chat');
      final released = k.release();
      await stopStarted.future;
      final next = k.acquire('新角色 / chat');
      finishStop.complete();
      await Future.wait([released, next]);
      expect(k.running, isTrue);
      expect(k.label, '新角色 / chat');
      expect(calls.map((c) => c.method), ['start', 'stop', 'update']);
      expect((calls.last.arguments as Map)['text'], '新角色 / chat');
    } finally {
      await k.release();
    }
  });

  test('同 key 并发 acquire 等待在途启动完成，不提前报告成功', () async {
    final started = Completer<void>();
    final finishStart = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'start') {
            started.complete();
            await finishStart.future;
          }
          return null;
        });
    final k = RemoteKeepAlive(idleTimeout: const Duration(seconds: 30));
    try {
      final first = k.acquire('角色 / chat');
      await started.future;
      var secondDone = false;
      final second = k
          .acquire('角色 / chat')
          .whenComplete(() => secondDone = true);
      await Future<void>.delayed(Duration.zero);
      final earlyCompletion = secondDone;
      finishStart.complete();
      await Future.wait([first, second]);
      expect(earlyCompletion, isFalse);
      expect(secondDone, isTrue);
      expect(k.running, isTrue);
      expect(calls.map((c) => c.method), ['start']);
    } finally {
      await k.release();
    }
  });

  test('同 key 并发 acquire 在首次启动失败时共同等待回滚，之后仍可重试', () async {
    final started = Completer<void>();
    final finishStart = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'start' && calls.length == 1) {
            started.complete();
            await finishStart.future;
            throw PlatformException(code: 'UNAVAILABLE', message: 'system');
          }
          return null;
        });
    final k = RemoteKeepAlive(idleTimeout: const Duration(seconds: 30));
    try {
      final first = k.acquire('角色 / chat');
      await started.future;
      var secondDone = false;
      final second = k
          .acquire('角色 / chat')
          .whenComplete(() => secondDone = true);
      await Future<void>.delayed(Duration.zero);
      final earlyCompletion = secondDone;
      finishStart.complete();
      await Future.wait([first, second]);
      expect(earlyCompletion, isFalse);
      expect(secondDone, isTrue);
      expect(k.running, isFalse);
      expect(k.label, isNull);
      await k.acquire('角色 / chat');
      expect(k.running, isTrue);
      expect(calls.map((c) => c.method), ['start', 'start']);
    } finally {
      await k.release();
    }
  });

  test('通知文案：优先角色名，找不到退回头像名，聊天去掉 .jsonl', () {
    final chars = [const CharacterCard(avatar: 'Alice.png', name: '爱丽丝')];
    expect(remoteKeepAliveText('Alice.png', '酒馆之夜.jsonl', chars), '爱丽丝 / 酒馆之夜');
    expect(remoteKeepAliveText('Nox.png', 'Main', chars), 'Nox / Main');
  });
}
