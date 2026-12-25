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
  Timer? _idle;

  bool get running => _label != null;
  String? get label => _label;

  /// 开始或更新常驻通知；同样的文案与目标不重复过通道。
  Future<void> acquire(
    String text, {
    String avatar = '',
    String chat = '',
  }) async {
    _armIdle();
    final key = '$text\u0000$avatar\u0000$chat';
    if (_label != null && _lastKey == key) return;
    final updating = _label != null;
    _label = text;
    _lastKey = key;
    await _invoke(updating ? 'update' : 'start', {
      'text': text,
      'avatar': avatar,
      'chat': chat,
    });
  }

  /// 每次拿到 observe 就续一次命。
  void touch() {
    if (_label == null) return;
    _armIdle();
  }

  Future<void> release() async {
    _idle?.cancel();
    _idle = null;
    if (_label == null) return;
    _label = null;
    _lastKey = null;
    await _invoke('stop');
  }

  void _armIdle() {
    _idle?.cancel();
    _idle = Timer(idleTimeout, () => unawaited(release()));
  }

  Future<void> _invoke(String method, [Map<String, Object?>? args]) async {
    try {
      await channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // 桌面 / 测试没有原生宿主。
    } on PlatformException {
      // 系统拒绝只影响后台保活，不打断发送流程。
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
