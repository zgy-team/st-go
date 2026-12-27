import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:st_protocol/st_protocol.dart';

const kForegroundChannel = 'stgo/foreground';

/// Android 前台服务桥（设计稿 §8.5/§9）：待回复期间保活，常驻通知显示
/// 「遥控中：角色 / 聊天」。桌面/测试环境没有原生实现时静默忽略。
class RemoteKeepAlive {
  RemoteKeepAlive({
    this.channel = const MethodChannel(kForegroundChannel),
    this.idleTimeout = const Duration(minutes: 5),
  });

  final MethodChannel channel;

  /// 5 分钟没有 [touch] 就自动停服（「无活动自动停服」）。
  final Duration idleTimeout;

  String? _label;
  String? _lastKey;
  String _lastAvatar = '';
  String _lastChat = '';

  /// 最近一次确实成功穿过通道的通知状态，用于失败时回滚并支持重试。
  String? _nativeLabel;
  String? _nativeKey;
  Future<void>? _drainFuture;
  int _revision = 0;
  Timer? _idle;

  bool get running => _label != null;
  String? get label => _label;

  /// 开始或更新常驻通知；同样的文案与目标不重复过通道。
  Future<void> acquire(String text, {String avatar = '', String chat = ''}) {
    _armIdle();
    final key = '$text\u0000$avatar\u0000$chat';
    if (_label != null && _lastKey == key) {
      // 相同目标已经成功对齐时无需再走通道；若上一次启动/更新仍在途，
      // 后来者必须等待同一个结果，不能在原生确认前提前报告保活成功。
      return _drainFuture ?? Future<void>.value();
    }
    _label = text;
    _lastKey = key;
    _lastAvatar = avatar;
    _lastChat = chat;
    _revision++;
    return _requestDrain();
  }

  /// 每次拿到 observe 就续一次命。
  void touch() {
    if (_label == null) return;
    _armIdle();
  }

  Future<void> release() {
    _idle?.cancel();
    _idle = null;
    if (_label == null) {
      if (_nativeKey == null) return Future.value();
      return _requestDrain();
    }
    _label = null;
    _lastKey = null;
    _lastAvatar = '';
    _lastChat = '';
    _revision++;
    return _requestDrain();
  }

  void _armIdle() {
    _idle?.cancel();
    _idle = Timer(idleTimeout, () => unawaited(release()));
  }

  Future<void> _requestDrain() {
    final running = _drainFuture;
    if (running != null) return running;
    final future = _drain().whenComplete(() => _drainFuture = null);
    _drainFuture = future;
    return future;
  }

  /// 串行把原生通知对齐到最新期望状态；通道失败时回滚乐观状态，下一次 acquire
  /// 仍能对同一文案重试，而不是被去重误判为“已经启动”。
  Future<void> _drain() async {
    while (true) {
      final wantedLabel = _label;
      final wantedKey = _lastKey;
      final wantedRevision = _revision;
      if (wantedLabel == null) {
        if (_nativeKey == null) return;
        final ok = await _invoke('stop');
        if (!ok) {
          // stop 失败期间如果已经来了新的 acquire，不能停在旧通知上；
          // 继续对齐新期望（update 可把旧前台通知更新到新目标）。
          if (_revision != wantedRevision) continue;
          return;
        }
        _nativeLabel = null;
        _nativeKey = null;
        continue;
      }
      if (_nativeLabel == wantedLabel && _nativeKey == wantedKey) return;
      final updating = _nativeKey != null;
      final wantedAvatar = _lastAvatar;
      final wantedChat = _lastChat;
      final ok = await _invoke(updating ? 'update' : 'start', {
        'text': wantedLabel,
        'avatar': wantedAvatar,
        'chat': wantedChat,
      });
      if (ok) {
        _nativeLabel = wantedLabel;
        _nativeKey = wantedKey;
        continue;
      }
      // 失败可能是并发期间期望已再次变化：只有仍是当前期望才回滚，否则继续
      // 对齐到较新的期望，不能让旧失败的乐观值覆盖较新一次请求。
      if (_revision == wantedRevision) {
        _label = _nativeLabel;
        _lastKey = _nativeKey;
        if (_label == null) {
          _idle?.cancel();
          _idle = null;
        }
        return;
      }
      // 即使新期望与旧请求文案相同（release 后重新 acquire），revision 也已
      // 改变：必须重试一次，不能把这次失败当成新请求的失败直接回滚。
      continue;
    }
  }

  Future<bool> _invoke(String method, [Map<String, Object?>? args]) async {
    try {
      await channel.invokeMethod<void>(method, args);
      return true;
    } on MissingPluginException {
      // 桌面 / 测试没有原生宿主。
      return true;
    } on PlatformException {
      // 系统拒绝只影响后台保活，不打断发送流程；交给调用方记录失败并重试。
      return false;
    }
  }
}

final remoteKeepAliveProvider = Provider<RemoteKeepAlive>((ref) {
  final keepAlive = RemoteKeepAlive();
  ref.onDispose(() => unawaited(keepAlive.release()));
  return keepAlive;
});

/// 常驻通知内容：「角色名 / 聊天 id」；角色名查不到就退回头像文件名。
String remoteKeepAliveText(
  String avatar,
  String chat,
  List<CharacterCard> characters,
) {
  var name = avatar;
  if (name.toLowerCase().endsWith('.png')) {
    name = name.substring(0, name.length - 4);
  }
  for (final c in characters) {
    if (c.avatar == avatar) {
      name = c.name;
      break;
    }
  }
  final chatId = chat.endsWith('.jsonl')
      ? chat.substring(0, chat.length - 6)
      : chat;
  return '$name / $chatId';
}
