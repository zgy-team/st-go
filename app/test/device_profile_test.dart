import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/core/device_profile.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(DeviceProfile.deviceChannel);

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('低内存设备与堆上限低于 256MB 走低档，标准设备保持 64MiB/160 窗口', () {
    expect(
      ReaderCacheBudget.forMemory(
        const DeviceMemoryProfile(lowRam: true, memoryClassMb: 512),
      ),
      same(ReaderCacheBudget.lowTier),
      reason: '宿主明确标记低内存时必须走低档',
    );
    expect(
      ReaderCacheBudget.forMemory(
        const DeviceMemoryProfile(lowRam: false, memoryClassMb: 192),
      ),
      same(ReaderCacheBudget.lowTier),
    );
    expect(
      ReaderCacheBudget.forMemory(
        const DeviceMemoryProfile(lowRam: false, memoryClassMb: 256),
      ),
      same(ReaderCacheBudget.standard),
    );
    expect(
      ReaderCacheBudget.forMemory(const DeviceMemoryProfile()),
      same(ReaderCacheBudget.standard),
    );
    expect(ReaderCacheBudget.standard.imageMaxBytes, 64 * 1024 * 1024);
    expect(ReaderCacheBudget.standard.imageMaxEntries, 256);
    expect(ReaderCacheBudget.standard.renderCacheCapacity, 160);
    expect(ReaderCacheBudget.lowTier.imageMaxBytes, 32 * 1024 * 1024);
    expect(ReaderCacheBudget.lowTier.imageMaxEntries, 128);
    expect(ReaderCacheBudget.lowTier.renderCacheCapacity, 80);
  });

  test('DeviceProfile.load 解析宿主 memoryInfo 并更新预算', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'memoryInfo');
      calls++;
      return {'lowRam': true, 'memoryClassMb': 192};
    });

    final profile = DeviceProfile();
    expect(profile.budget, same(ReaderCacheBudget.standard), reason: '加载前保持默认');
    await profile.load();
    expect(calls, 1);
    expect(profile.memory.lowRam, isTrue);
    expect(profile.memory.memoryClassMb, 192);
    expect(profile.budget, same(ReaderCacheBudget.lowTier));

    messenger.setMockMethodCallHandler(channel, (call) async {
      return {'lowRam': false, 'memoryClassMb': 384};
    });
    await profile.load();
    expect(profile.memory.lowRam, isFalse);
    expect(profile.memory.memoryClassMb, 384);
    expect(profile.budget, same(ReaderCacheBudget.standard));
  });

  test('宿主通道缺失或异常时回退标准档，不阻断启动', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, null);
    final desktop = DeviceProfile();
    await desktop.load();
    expect(desktop.memory, same(DeviceMemoryProfile.standard));
    expect(desktop.budget, same(ReaderCacheBudget.standard));

    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'UNAVAILABLE');
    });
    final failing = DeviceProfile();
    await failing.load();
    expect(failing.memory, same(DeviceMemoryProfile.standard));
    expect(failing.budget, same(ReaderCacheBudget.standard));

    messenger.setMockMethodCallHandler(channel, (call) async {
      return {'lowRam': 'yes', 'memoryClassMb': -1};
    });
    final malformed = DeviceProfile();
    await malformed.load();
    expect(malformed.memory.lowRam, isFalse);
    expect(malformed.memory.memoryClassMb, isNull);
    expect(malformed.budget, same(ReaderCacheBudget.standard));
  });
}
