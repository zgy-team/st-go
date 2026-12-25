import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';

/// 网络可达性事件源（可注入，便于主机测试与平台隔离）。
abstract class NetworkStatusSource {
  /// 当前是否有可用网络传输；探测失败时调用方应按在线处理并依赖请求重试。
  Future<bool> current();

  /// 传输状态变化；true 表示至少存在一种可用网络。
  Stream<bool> get changes;
}

/// 基于 connectivity_plus 的平台实现。
///
/// 只表示系统网络传输是否可用（Wi-Fi/蜂窝/以太网），不保证酒馆服务器可达；
/// 真正的服务器可达性仍由请求结果决定，避免把“有网但酒馆离线”误判为已连接。
class PlatformNetworkStatus implements NetworkStatusSource {
  PlatformNetworkStatus({Connectivity? connectivity})
    : _connectivity = connectivity ?? Connectivity();

  final Connectivity _connectivity;

  static bool _hasTransport(List<ConnectivityResult> results) =>
      results.any((result) => result != ConnectivityResult.none);

  @override
  Future<bool> current() async {
    try {
      return _hasTransport(await _connectivity.checkConnectivity());
    } on Object {
      // 主机测试或平台通道暂不可用时按在线处理，由 observe 的退避重试兜底。
      return true;
    }
  }

  @override
  Stream<bool> get changes =>
      _connectivity.onConnectivityChanged.map(_hasTransport).distinct();
}
