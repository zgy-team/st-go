import 'package:flutter/services.dart';

/// 设备内存档位（宿主只读上报，不涉及任何账号或用户数据）。
class DeviceMemoryProfile {
  const DeviceMemoryProfile({this.lowRam = false, this.memoryClassMb});

  /// 宿主明确标记的低内存设备（Android `ActivityManager.isLowRamDevice`）。
  final bool lowRam;

  /// 宿主给本应用的堆上限（Android `ActivityManager.getMemoryClass()`），
  /// 非 Android / 通道不可用时为 null。
  final int? memoryClassMb;

  static const standard = DeviceMemoryProfile();
}

/// 阅读器进程内缓存预算。预算只影响内存中的缓存容量，不改变数据完整性、
/// 网络请求、同步语义或任何协议字段。
class ReaderCacheBudget {
  const ReaderCacheBudget({
    required this.imageMaxBytes,
    required this.imageMaxEntries,
    required this.renderCacheCapacity,
  });

  /// 配图缓存字节上限（硬门不允许超过 64 MiB）。
  final int imageMaxBytes;

  /// 配图缓存条目上限。
  final int imageMaxEntries;

  /// 正文投影/渲染结果 LRU 的有界容量（楼层数）。
  final int renderCacheCapacity;

  /// 标准档：2000 楼长聊 + 64 MiB 图片 LRU。
  static const standard = ReaderCacheBudget(
    imageMaxBytes: 64 * 1024 * 1024,
    imageMaxEntries: 256,
    renderCacheCapacity: 160,
  );

  /// 低内存档：图片缓存减半、窗口约减半，优先避免 OOM 与频繁全量淘汰。
  static const lowTier = ReaderCacheBudget(
    imageMaxBytes: 32 * 1024 * 1024,
    imageMaxEntries: 128,
    renderCacheCapacity: 80,
  );

  /// 由设备内存信息选择档位。宿主低内存标记，或堆上限低于 256 MiB 时走低档。
  static ReaderCacheBudget forMemory(DeviceMemoryProfile memory) {
    final classMb = memory.memoryClassMb;
    final low = memory.lowRam || (classMb != null && classMb < 256);
    return low ? lowTier : standard;
  }
}

/// 启动时探测一次设备档位；失败（桌面、测试、通道缺失）回退标准档，
/// 不影响启动与阅读功能。
class DeviceProfile {
  DeviceProfile({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('stgo/device');

  static const deviceChannel = 'stgo/device';
  static final DeviceProfile instance = DeviceProfile();

  final MethodChannel _channel;
  DeviceMemoryProfile _memory = DeviceMemoryProfile.standard;

  DeviceMemoryProfile get memory => _memory;

  ReaderCacheBudget get budget => ReaderCacheBudget.forMemory(_memory);

  /// 只读探测宿主内存信息；任何异常都回退标准档，不阻断启动。
  Future<void> load() async {
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>('memoryInfo');
      if (raw == null) {
        _memory = DeviceMemoryProfile.standard;
        return;
      }
      final low = raw['lowRam'] == true;
      final classRaw = raw['memoryClassMb'];
      final classMb = classRaw is num && classRaw > 0 ? classRaw.toInt() : null;
      _memory = DeviceMemoryProfile(lowRam: low, memoryClassMb: classMb);
    } on MissingPluginException {
      _memory = DeviceMemoryProfile.standard;
    } on PlatformException {
      _memory = DeviceMemoryProfile.standard;
    } on Object {
      _memory = DeviceMemoryProfile.standard;
    }
  }
}
